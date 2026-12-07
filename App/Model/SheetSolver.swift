//
//  SheetSolver.swift
//  The Physical tab's state: the photos you added, and the solved sheet.
//

import AppKit
import Combine

struct SheetPhoto: Identifiable {
    let id = UUID()
    let image: CGImage
    let name: String
}

@MainActor
final class SheetSolver: ObservableObject {

    enum State: Equatable {
        case idle
        case solving(since: Date)
        case failed(String)
    }

    static let maxPhotos = 8

    @Published private(set) var photos: [SheetPhoto] = []
    @Published private(set) var state: State = .idle
    @Published private(set) var result: SheetResult?
    @Published private(set) var seconds: Double = 0
    /// Something for Claude to know ("only the odd ones", "use the quadratic formula").
    @Published var note = ""
    /// Shown for a moment after adding photos didn't work.
    @Published private(set) var notice: String?

    /// When the whole-sheet double-check started, while it runs.
    @Published private(set) var checkingAll: Date?
    /// Questions being double-checked one at a time (number → when it started).
    @Published private(set) var checking: [String: Date] = [:]
    /// Why a double-check didn't work, by question number ("" is the whole sheet).
    @Published private(set) var checkErrors: [String: String] = [:]

    /// Quick questions about the sheet and Claude's answers, oldest first.
    @Published private(set) var chat: [SheetEngine.Exchange] = []
    /// The question number the next quick question is about (nil: the whole sheet).
    @Published var askAbout: String?
    /// Bumped to put the cursor in the question box.
    @Published private(set) var askFocus = 0

    private var task: Task<Void, Never>?
    /// Double-checks ("all", "q4") and the quick question ("ask") running now.
    private var jobs: [String: Task<Void, Never>] = [:]

    var isSolving: Bool { if case .solving = state { return true } else { return false } }
    var canCheck: Bool { result != nil && !photos.isEmpty && !isSolving && checkingAll == nil }
    var isAsking: Bool { chat.last.map { $0.answer == nil } ?? false }

    // MARK: - Photos

    func add(urls: [URL]) {
        var skipped: [String] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url), let image = SheetImages.load(data) else {
                skipped.append(url.lastPathComponent)
                continue
            }
            append(image, name: url.deletingPathExtension().lastPathComponent, skipped: &skipped)
        }
        notice = skipped.isEmpty ? nil : "Couldn't add \(skipped.joined(separator: ", "))."
    }

    /// A screenshot or photo copied to the clipboard (or photo files copied in Finder).
    func paste() {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            add(urls: urls)
            return
        }
        // Every picture on the clipboard (several photos copied at once become several pages).
        let images = (pasteboard.pasteboardItems ?? []).compactMap { item in
            (item.data(forType: .png) ?? item.data(forType: .tiff)).flatMap { SheetImages.load($0) }
        }
        guard !images.isEmpty else {
            notice = "There's no picture on the clipboard. Copy a photo or screenshot first."
            return
        }
        var skipped: [String] = []
        for image in images { append(image, name: "Pasted picture", skipped: &skipped) }
        notice = skipped.isEmpty ? nil : "Couldn't add \(skipped.joined(separator: ", "))."
    }

    private func append(_ image: CGImage, name: String, skipped: inout [String]) {
        guard photos.count < Self.maxPhotos else {
            skipped.append("\(name) (\(Self.maxPhotos) pages at most)")
            return
        }
        photos.append(SheetPhoto(image: image, name: name))
    }

    func remove(_ id: SheetPhoto.ID) {
        photos.removeAll { $0.id == id }
    }

    func move(_ id: SheetPhoto.ID, by offset: Int) {
        guard let from = photos.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard photos.indices.contains(to) else { return }
        photos.swapAt(from, to)
    }

    /// Starts over: no photos, no answers.
    func clear() {
        stop()
        cancelJobs()
        photos = []
        result = nil
        notice = nil
        chat = []
        askAbout = nil
        state = .idle
    }

    // MARK: - Solving

    func solve(options: ClaudeCLI.Options) {
        guard !photos.isEmpty, task == nil else { return }
        var options = options
        // A whole sheet takes longer than one question.
        options.timeoutSeconds = max(options.timeoutSeconds, 300) + Double(photos.count - 1) * 120
        let images = photos.map(\.image), note = note, started = Date()
        cancelJobs()
        notice = nil
        state = .solving(since: started)
        task = Task {
            do {
                let solved = try await SheetEngine.solve(photos: images, note: note, options: options)
                result = solved
                seconds = Date().timeIntervalSince(started)
                state = solved.readable ? .idle : .failed("Couldn't read the sheet: \(solved.unreadableReason)")
            } catch let failure as ClaudeCLI.Failure {
                state = failure == .stopped ? .idle : .failed(failure == .timedOut
                    ? "Claude didn't finish in time. Try fewer pages at once, or press Solve Sheet again."
                    : failure.message)
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
            }
            task = nil
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if isSolving { state = .idle }
    }

    // MARK: - Double-checking

    /// Claude solves every question again its own way and fixes what was wrong.
    func checkAll(options: ClaudeCLI.Options) {
        guard let sheet = result, canCheck else { return }
        let options = checkOptions(options), images = photos.map(\.image), note = note
        checkingAll = Date()
        checkErrors = [:]
        jobs["all"] = Task {
            do {
                let checked = try await SheetEngine.doubleCheck(sheet, photos: images, note: note, options: options)
                if checked.questions.isEmpty {
                    checkErrors[""] = "The double-check came back empty. Try again."
                } else {
                    result = checked
                }
            } catch {
                checkErrors[""] = Self.message(error)
            }
            checkingAll = nil
            jobs["all"] = nil
        }
    }

    func stopCheckingAll() {
        jobs["all"]?.cancel()
        jobs["all"] = nil
        checkingAll = nil
    }

    /// Claude solves question `number` again its own way, and fixes it if it was wrong.
    func check(_ number: String, options: ClaudeCLI.Options) {
        guard let question = result?.questions.first(where: { $0.number == number }), canCheck,
              checking[number] == nil else { return }
        let options = checkOptions(options), images = photos.map(\.image), note = note
        checking[number] = Date()
        checkErrors[number] = nil
        jobs["q" + number] = Task {
            do {
                let checked = try await SheetEngine.doubleCheck(question, photos: images, note: note, options: options)
                if let index = result?.questions.firstIndex(where: { $0.number == number }) {
                    result?.questions[index] = checked
                }
            } catch {
                checkErrors[number] = Self.message(error)
            }
            checking[number] = nil
            jobs["q" + number] = nil
        }
    }

    /// Checking takes as long as solving, and is worth thinking hard about.
    private func checkOptions(_ options: ClaudeCLI.Options) -> ClaudeCLI.Options {
        var options = options
        options.effort = "high"
        options.timeoutSeconds = max(options.timeoutSeconds, 300) + Double(max(0, photos.count - 1)) * 120
        return options
    }

    // MARK: - Quick questions

    /// Puts the cursor in the question box, about question `number` (nil: the whole sheet).
    func focusAsk(about number: String?) {
        askAbout = number
        askFocus += 1
    }

    /// A quick question ("how is √72 = 6√2?") about the solved sheet.
    func ask(_ text: String, options: ClaudeCLI.Options) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let sheet = result, !isAsking else { return }
        var options = options
        options.effort = options.effort == "low" ? "low" : "medium"   // a quick answer
        options.timeoutSeconds = max(options.timeoutSeconds, 180)
        let earlier = chat, about = askAbout, images = photos.map(\.image)
        let exchange = SheetEngine.Exchange(about: about, question: text)
        chat.append(exchange)
        jobs["ask"] = Task {
            var answer: String, failed = false
            do {
                answer = try await SheetEngine.ask(text, about: about, sheet: sheet, photos: images,
                                                   earlier: earlier, options: options)
            } catch {
                answer = Self.message(error) ?? "Stopped."
                failed = true
            }
            if let index = chat.firstIndex(where: { $0.id == exchange.id }) {
                chat[index].answer = answer
                chat[index].failed = failed
            }
            jobs["ask"] = nil
        }
    }

    func stopAsking() {
        jobs["ask"]?.cancel()
        jobs["ask"] = nil
        if let index = chat.indices.last, chat[index].answer == nil {
            chat[index].answer = "Stopped."
            chat[index].failed = true
        }
    }

    func clearChat() {
        stopAsking()
        chat = []
    }

    private func cancelJobs() {
        jobs.values.forEach { $0.cancel() }
        jobs = [:]
        checkingAll = nil
        checking = [:]
        checkErrors = [:]
        if let index = chat.indices.last, chat[index].answer == nil {
            chat[index].answer = "Stopped."
            chat[index].failed = true
        }
    }

    /// What to show for a failure, or nil when it was stopped on purpose.
    private static func message(_ error: Error) -> String? {
        switch error {
        case let failure as ClaudeCLI.Failure:
            if failure == .stopped { return nil }
            return failure == .timedOut ? "Claude didn't finish in time. Try again." : failure.message
        case is CancellationError:
            return nil
        default:
            return error.localizedDescription
        }
    }

    /// For pictures of the app: a quick question and its answer.
    func showSavedChat(_ question: String, about: String?, answer: String) {
        var exchange = SheetEngine.Exchange(about: about, question: question)
        exchange.answer = answer
        chat.append(exchange)
    }

    /// For pictures of the app (`--snapshot --demo=physical`): a saved answer, without asking Claude.
    func showSaved(_ result: SheetResult, seconds: Double) {
        self.result = result
        self.seconds = seconds
        state = .idle
    }
}
