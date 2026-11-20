//
//  Assistant.swift
//  DeltaMath Assistant's "brain": the watched window, the capture loop,
//  noticing new questions, solving them, the history, and typing answers.
//  The window (UI/) only shows what's here and calls these functions.
//
//  How watching works (Window Watcher's loop, plus question tracking):
//    1. Every 1.5 seconds: a screenshot of the DeltaMath window.
//    2. Same as the last one? Nothing happens.
//    3. Changed? Wait until it stops changing (so a page that's still
//       loading or a box you're typing into isn't read half-done).
//    4. Read its text on the Mac (no Claude) and compare with the question
//       that's already solved (QuestionTracker). Same question → only look
//       for "Correct!" / "Incorrect". New question → solve it (SolveEngine).
//    5. A question you go back to is shown again from memory, without Claude.
//  Only one solve runs at a time; a newer question replaces an older one.
//

import AppKit
import Observation
import SwiftData

@MainActor
@Observable
final class Assistant {

    enum Activity: Equatable {
        case noWindow
        case watching
        case paused
        case settling              // the screen is changing; waiting for it to stop
        case analyzing(String)     // with the current step
        case unreadable(String)
        case problem(String)
    }

    /// The question on screen and what's known about it.
    struct Current {
        var solution: Solution?        // nil when the screen shows no math question
        var historyID: PersistentIdentifier?
        var anchorLines: [String]      // the text on screen when it was solved
        var anchorThumbnail: Thumbnail?
        var feedback: Feedback?
        var entered = false
        var screenshot: NSImage?
    }

    let preferences: Preferences
    let typer = AnswerTyper()
    @ObservationIgnored var modelContext: ModelContext?
    @ObservationIgnored var showMainWindow: (() -> Void)?

    // Permissions and setup
    var hasScreenRecording = ScreenPermission.isGranted
    var hasAccessibility = Permissions.hasAccessibility
    var claudeProblem: String?

    // The window
    var availableWindows: [CaptureWindow] = []
    var watched: CaptureWindow?
    var isPaused = false
    var preview: NSImage?
    var lastCapture: Date?
    var captureProblem: String?
    var showingWindowPicker = false

    // The question
    var activity: Activity = .noWindow
    var current: Current?
    /// A question from the history you clicked (shown instead of the live one).
    var shownHistoryID: PersistentIdentifier?
    var analysisStarted: Date?
    var needsEntryConfirmation = false
    var notice: String?
    var shortcutProblems: [String] = []

    // MARK: - Internal state
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var latestFrame: Frame?
    @ObservationIgnored private var lastThumbnail: Thumbnail?
    @ObservationIgnored private var changePendingSince: Date?
    @ObservationIgnored private var analyzingLines: [String]?
    @ObservationIgnored private var unreadableTries = 0
    @ObservationIgnored private var retryAfter = Date.distantPast
    @ObservationIgnored private var lastPermissionCheck = Date.distantPast
    @ObservationIgnored private var registered: [HotKeys.Shortcut] = []
    /// Recently solved questions, so going back to one doesn't ask Claude again.
    @ObservationIgnored private var recent: [Current] = []

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    // MARK: - Starting up

    func begin() {
        guard timer == nil else { return }
        SolveEngine.cleanOldJobs()
        preferences.applyAppearance()
        registerShortcuts()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        Task {
            claudeProblem = await ClaudeCLI.checkSetup()?.message
            await refreshWindows()
            resumeLastWindow()
        }
    }

    func shutdown() {
        analysisTask?.cancel()
        captureTask?.cancel()
        typer.stop()
        timer?.invalidate()
    }

    private func tick() {
        if Date().timeIntervalSince(lastPermissionCheck) >= 1 {
            lastPermissionCheck = Date()
            let screen = ScreenPermission.isGranted, access = Permissions.hasAccessibility
            if screen != hasScreenRecording { hasScreenRecording = screen }
            if access != hasAccessibility { hasAccessibility = access }
        }
        guard watched != nil, !isPaused, captureTask == nil, hasScreenRecording else { return }
        if let lastCapture, Date().timeIntervalSince(lastCapture) < preferences.captureInterval { return }
        lastCapture = Date()
        captureTask = Task {
            await captureAndHandle()
            captureTask = nil
        }
    }

    // MARK: - Choosing the window

    func refreshWindows() async {
        do {
            availableWindows = try await WindowCapture.listWindows()
            captureProblem = nil
        } catch let error as CaptureError {
            captureProblem = error.message
            if error == .noPermission { hasScreenRecording = false }
        } catch {
            captureProblem = error.localizedDescription
        }
    }

    func choose(_ window: CaptureWindow) {
        generation += 1
        analysisTask?.cancel()
        analysisTask = nil
        analyzingLines = nil
        typer.reset()
        current = nil
        recent = []
        shownHistoryID = nil
        latestFrame = nil
        lastThumbnail = nil
        preview = nil
        captureProblem = nil
        unreadableTries = 0
        retryAfter = .distantPast
        changePendingSince = Date()   // take a first look as soon as the screen is steady
        watched = window
        isPaused = false
        activity = .watching
        lastCapture = nil
        UserDefaults.standard.set([window.appName, window.title], forKey: "lastWindow")
    }

    func stopWatching() {
        generation += 1
        analysisTask?.cancel()
        watched = nil
        preview = nil
        activity = .noWindow
        UserDefaults.standard.removeObject(forKey: "lastWindow")
    }

    /// Picks the DeltaMath window by itself: the one watched last time, or the only DeltaMath window open.
    private func resumeLastWindow() {
        guard watched == nil else { return }
        if preferences.resumeOnLaunch, let saved = UserDefaults.standard.stringArray(forKey: "lastWindow"), saved.count == 2,
           let match = availableWindows.first(where: { $0.appName == saved[0] && $0.title == saved[1] })
            ?? availableWindows.first(where: { $0.appName == saved[0] && $0.looksLikeDeltaMath }) {
            choose(match)
            return
        }
        let deltaMath = availableWindows.filter(\.looksLikeDeltaMath)
        if deltaMath.count == 1 {
            choose(deltaMath[0])
        }
    }

    func togglePause() {
        guard watched != nil else { return }
        isPaused.toggle()
        if isPaused {
            activity = .paused
        } else {
            activity = analysisTask == nil ? .watching : activity
            lastCapture = nil
        }
    }

    // MARK: - The capture loop

    private func captureAndHandle() async {
        guard let window = watched else { return }
        let started = generation
        do {
            let frame = try await WindowCapture.capture(window.windowID, sizes: preferences.captureSizes)
            guard started == generation, watched?.windowID == frame.window.windowID else { return }
            captureProblem = nil
            if frame.window.title != watched?.title { watched = frame.window }
            latestFrame = frame
            if preferences.showPreview { preview = NSImage(cgImage: frame.overview, size: .zero) }
            await handle(frame)
        } catch let error as CaptureError {
            guard started == generation else { return }
            captureProblem = error.message
            if error == .noPermission { hasScreenRecording = false }
            if error == .windowClosed { await relocate(window) }
        } catch {
            captureProblem = error.localizedDescription
        }
    }

    /// The window closed (a reloaded page or a new browser window): look for it again.
    private func relocate(_ old: CaptureWindow) async {
        await refreshWindows()
        if let replacement = availableWindows.first(where: { $0.pid == old.pid && $0.title == old.title })
            ?? availableWindows.first(where: { $0.pid == old.pid && $0.looksLikeDeltaMath }) {
            watched = replacement
            captureProblem = nil
        }
    }

    private func handle(_ frame: Frame) async {
        guard let thumbnail = frame.thumbnail else { return }
        let changed = ChangeDetector.changed(lastThumbnail, thumbnail, settings: preferences.changeSettings)
        lastThumbnail = thumbnail
        if changed {
            if changePendingSince == nil { changePendingSince = Date() }
            // Keep waiting while it changes, unless it never stops (a clock or an animation).
            guard Date().timeIntervalSince(changePendingSince!) >= preferences.maxSettleSeconds else {
                if analysisTask == nil && !isPaused && current == nil { activity = .settling }
                return
            }
        }
        guard changePendingSince != nil else { return }   // nothing new since the last look
        changePendingSince = nil
        await screenSettled(frame)
    }

    /// The screen stopped changing: is it still the same question?
    private func screenSettled(_ frame: Frame) async {
        let started = generation
        let lines = await ScreenReader.lines(in: frame.full)
        guard started == generation else { return }
        let now = QuestionTracker.significantLines(lines)

        // A solve is already running: let it finish unless the question moved on.
        if let analyzingLines {
            if QuestionTracker.sameQuestion(anchor: QuestionTracker.significantLines(analyzingLines), now: now) { return }
            startAnalysis(frame, lines: lines)
            return
        }

        if var current {
            let same = QuestionTracker.sameQuestion(anchor: QuestionTracker.significantLines(current.anchorLines), now: now)
            if same && !bigChange(current.anchorThumbnail, frame.thumbnail) {
                noticeFeedback(lines, in: &current)
                self.current = current
                if case .settling = activity { activity = .watching }
                return
            }
            noticeFeedback(lines, in: &current)
            self.current = current
            // A question you went back to: show it again without asking Claude.
            if let earlier = recent.first(where: {
                QuestionTracker.sameQuestion(anchor: QuestionTracker.significantLines($0.anchorLines), now: now)
                    && !bigChange($0.anchorThumbnail, frame.thumbnail)
            }), earlier.historyID != current.historyID {
                remember(current)
                self.current = earlier
                typer.reset()
                activity = isPaused ? .paused : .watching
                return
            }
        }

        guard preferences.autoAnalyze else {
            notice = "The screen changed. Press Analyze Now to solve what's on it."
            activity = isPaused ? .paused : .watching
            return
        }
        guard Date() >= retryAfter else { return }   // just failed; wait a little before asking again
        startAnalysis(frame, lines: lines)
    }

    /// True when most of the picture is different (a new graph with the same words, a new page).
    private func bigChange(_ a: Thumbnail?, _ b: Thumbnail?) -> Bool {
        guard let a, let b, a.width == b.width, a.height == b.height else { return true }
        let changed = ChangeDetector.changedPixels(a, b, tolerance: preferences.pixelTolerance)
        return Double(changed) > 0.15 * Double(b.width * b.height)
    }

    private func noticeFeedback(_ lines: [String], in current: inout Current) {
        guard current.solution != nil, current.feedback == nil else { return }
        let added = QuestionTracker.addedLines(anchor: current.anchorLines, now: lines)
        guard let feedback = QuestionTracker.feedback(in: added) else { return }
        current.feedback = feedback
        if let id = current.historyID, let item = modelContext?.model(for: id) as? HistoryItem {
            item.feedback = feedback.rawValue
            try? modelContext?.save()
        }
    }

    // MARK: - Solving

    /// Solves what's on screen now, even if it was solved before.
    func analyzeNow() {
        guard watched != nil else { showingWindowPicker = true; return }
        notice = nil
        retryAfter = .distantPast
        Task {
            await captureAndHandleForced()
        }
    }

    private func captureAndHandleForced() async {
        guard let window = watched else { return }
        do {
            let frame = try await WindowCapture.capture(window.windowID, sizes: preferences.captureSizes)
            latestFrame = frame
            lastThumbnail = frame.thumbnail
            if preferences.showPreview { preview = NSImage(cgImage: frame.overview, size: .zero) }
            let lines = await ScreenReader.lines(in: frame.full)
            startAnalysis(frame, lines: lines, force: true)
        } catch let error as CaptureError {
            captureProblem = error.message
            activity = .problem(error.message)
        } catch {
            activity = .problem(error.localizedDescription)
        }
    }

    private var solveSettings: SolveSettings {
        SolveSettings(options: preferences.claudeOptions, secondOptions: preferences.secondOptions,
                      secondSolve: preferences.secondSolve, reconcile: preferences.reconcile,
                      sizes: preferences.captureSizes)
    }

    private func startAnalysis(_ frame: Frame, lines: [String], force: Bool = false) {
        analysisTask?.cancel()
        generation += 1
        let mine = generation
        analyzingLines = lines
        analysisStarted = Date()
        notice = nil
        activity = .analyzing("Reading the question…")
        let settings = solveSettings
        let title = frame.window.title
        analysisTask = Task {
            do {
                let solution = try await SolveEngine.solve(full: frame.full, overview: frame.overview, windowTitle: title,
                                                           settings: settings) { [weak self] step in
                    Task { @MainActor in
                        if self?.generation == mine { self?.activity = .analyzing(step) }
                    }
                }
                guard mine == generation else { return }
                finish(solution, frame: frame, lines: lines, force: force)
            } catch is CancellationError {
                return
            } catch let failure as ClaudeCLI.Failure {
                guard mine == generation else { return }
                if failure == .stopped { return }
                fail(failure.message)
                if failure == .notInstalled || failure == .notLoggedIn || failure == .tooOld {
                    claudeProblem = failure.message
                }
            } catch {
                guard mine == generation else { return }
                fail(error.localizedDescription)
            }
            if mine == generation {
                analysisTask = nil
                analyzingLines = nil
            }
        }
    }

    private func fail(_ message: String) {
        activity = .problem(message)
        retryAfter = Date().addingTimeInterval(30)
    }

    private func finish(_ solution: Solution, frame: Frame, lines: [String], force: Bool) {
        let analysis = solution.analysis
        let anchor = Current(solution: nil, historyID: nil, anchorLines: lines, anchorThumbnail: frame.thumbnail,
                             screenshot: NSImage(cgImage: frame.overview, size: .zero))

        guard analysis.isMathQuestion else {
            current = anchor     // remembered, so the same screen isn't sent again
            activity = isPaused ? .paused : .watching
            notice = "No math question on screen."
            return
        }

        // Couldn't read it: take another picture and try again (twice), instead of guessing.
        guard analysis.readable else {
            unreadableTries += 1
            if unreadableTries <= 2 {
                activity = .unreadable("\(analysis.unreadableReason) Taking another look…")
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    await captureAndHandleForced()
                }
            } else {
                unreadableTries = 0
                activity = .unreadable("\(analysis.unreadableReason) Make the window bigger or zoom in (⌘+), then press Analyze Now.")
                var shown = anchor
                shown.solution = solution
                current = shown
            }
            return
        }
        unreadableTries = 0

        // The same question as before (the page scrolled, or a message appeared): keep the solution you have.
        if !force, var existing = current, let old = existing.solution, Self.sameQuestion(old.analysis, analysis) {
            existing.anchorLines = lines
            existing.anchorThumbnail = frame.thumbnail
            current = existing
            activity = isPaused ? .paused : .watching
            return
        }

        if let previous = current, previous.solution != nil { remember(previous) }
        var next = anchor
        next.solution = solution
        if let context = modelContext {
            let item = HistoryItem(solution: solution, windowTitle: frame.window.label,
                                   thumbnail: ImageTools.historyThumbnail(frame.overview))
            context.insert(item)
            try? context.save()
            next.historyID = item.persistentModelID
        }
        current = next
        shownHistoryID = nil
        typer.reset()
        activity = isPaused ? .paused : .watching
    }

    private func remember(_ question: Current) {
        recent.removeAll { $0.historyID == question.historyID }
        recent.insert(question, at: 0)
        if recent.count > 20 { recent.removeLast() }
    }

    /// Same question text and the same answers.
    static func sameQuestion(_ a: Analysis, _ b: Analysis) -> Bool {
        guard Latex.normalized(a.questionLatex) == Latex.normalized(b.questionLatex)
                || Latex.normalized(a.questionText) == Latex.normalized(b.questionText) else { return false }
        guard a.boxes.count == b.boxes.count else { return false }
        if !zip(a.boxes, b.boxes).allSatisfy({ Verifier.answersMatch($0, $1) }) { return false }
        return Set(a.correctChoices.map(\.label)) == Set(b.correctChoices.map(\.label))
    }

    // MARK: - What the window shows

    /// The solution in the Solution panel: a history item you clicked, or the live question.
    var shownSolution: Solution? {
        if let shownHistoryID, let item = modelContext?.model(for: shownHistoryID) as? HistoryItem {
            return item.solution
        }
        return current?.solution
    }

    var isShowingHistory: Bool { shownHistoryID != nil && shownHistoryID != current?.historyID }

    var isAnalyzing: Bool { if case .analyzing = activity { return true } else { return false } }

    var pill: (text: String, active: Bool) {
        switch activity {
        case .noWindow: return ("No window", false)
        case .watching: return ("Watching", true)
        case .paused: return ("Paused", false)
        case .settling: return ("Waiting for the page", true)
        case .analyzing: return ("Solving", true)
        case .unreadable: return ("Can't read it", false)
        case .problem: return ("Problem", false)
        }
    }

    // MARK: - Typing the answer

    var canEnter: Bool {
        guard !isShowingHistory, let solution = current?.solution, !typer.state.isWorking else { return false }
        return solution.analysis.answerKind != .graph && !solution.analysis.boxes.isEmpty
    }

    /// Types the answer into DeltaMath. Pressed in this app, or with the shortcut while you're in DeltaMath.
    func enterAnswer(confirmed: Bool = false) {
        guard let solution = current?.solution, !isShowingHistory else {
            notice = "There's no answer to type for the question on screen."
            return
        }
        guard !solution.analysis.boxes.isEmpty else {
            notice = solution.analysis.answerKind == .graph
                ? "This question is answered on a graph. The Solution panel says what to plot."
                : "This question is answered by picking a choice. The Solution panel shows which one."
            return
        }
        guard hasAccessibility else {
            notice = "Typing needs the Accessibility permission. Turn it on in the setup screen."
            showMainWindow?()
            return
        }
        guard !typer.state.isWorking else { return }
        let fromThisApp = NSApp.isActive
        if preferences.confirmUnverified && !solution.isVerified && !confirmed {
            needsEntryConfirmation = true
            if !fromThisApp { showMainWindow?() }
            return
        }
        if current?.entered == true && !confirmed && !fromThisApp {
            notice = "That answer was already typed. To type it again, press Type Again in the app."
            return
        }
        guard let watched, let target = WindowMatch.axWindow(for: watched) else {
            notice = "Can't find the DeltaMath window to type into. Is it minimized?"
            return
        }
        notice = nil
        let historyID = current?.historyID
        typer.enter(solution.analysis.boxes, into: target, settings: preferences.entrySettings,
                    bringToFront: NSApp.isActive) { [weak self] typer in
            guard let self, case .finished = typer.state, self.current?.historyID == historyID else { return }
            self.current?.entered = true
            if let historyID, let item = self.modelContext?.model(for: historyID) as? HistoryItem {
                item.entered = true
                try? self.modelContext?.save()
            }
        }
    }

    // MARK: - Shortcuts

    func registerShortcuts() {
        for shortcut in registered { HotKeys.shared.unregister(shortcut) }
        registered = []
        shortcutProblems = []
        let wanted: [(HotKeys.Shortcut, String, () -> Void)] = [
            (preferences.enterShortcut, "Enter Answer", { [weak self] in self?.enterAnswer() }),
            (preferences.analyzeShortcut, "Analyze Now", { [weak self] in self?.analyzeNow() }),
            (preferences.pauseShortcut, "Pause / Resume", { [weak self] in self?.togglePause() }),
            (preferences.showShortcut, "Show DeltaMath Assistant", { [weak self] in self?.showMainWindow?() }),
        ]
        for (shortcut, name, action) in wanted {
            if HotKeys.shared.register(shortcut, action: action) {
                registered.append(shortcut)
            } else {
                shortcutProblems.append("\(ShortcutText.describe(shortcut)) (\(name)) is taken by another app.")
            }
        }
    }
}
