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
import Carbon.HIToolbox
import Combine
import ScreenCaptureKit

@MainActor
final class Assistant: ObservableObject {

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
        var historyID: HistoryID?
        var anchorLines: [String]      // the text on screen when it was solved
        var anchorThumbnail: Thumbnail?
        var feedback: Feedback?
        var entered = false
        var screenshot: NSImage?
        /// How many times Auto mode solved it again after it was marked wrong.
        var retries = 0
        /// On a Positive Physics retry: the boxes whose answers didn't change (left as they are).
        var unchanged: Set<Int> = []
    }

    /// A solve that's a second try after the site marked the answer wrong.
    private struct Retry {
        var note: String
        var count: Int
        var previous: Analysis
    }

    let preferences: Preferences
    let typer = AnswerTyper()
    let history = HistoryStore()
    var showMainWindow: (() -> Void)?

    // Permissions and setup
    @Published var hasScreenRecording = ScreenPermission.isGranted
    @Published var hasAccessibility = Permissions.hasAccessibility
    @Published var claudeProblem: String?

    // The window
    @Published var availableWindows: [CaptureWindow] = []
    @Published var watched: CaptureWindow?
    @Published var isPaused = false
    /// The Physical tab: photos of a paper worksheet, solved all at once.
    let sheet = SheetSolver()
    @Published private(set) var physicalTab = false
    private var pausedForPhysical = false
    @Published var preview: NSImage?
    @Published var lastCapture: Date?
    @Published var captureProblem: String?
    @Published var showingWindowPicker = false

    // The question
    @Published var activity: Activity = .noWindow
    @Published var current: Current?
    /// A question from the history you clicked (shown instead of the live one).
    @Published var shownHistoryID: HistoryID?
    @Published var analysisStarted: Date?
    @Published var needsEntryConfirmation = false
    @Published var notice: String?
    /// What Auto mode is doing or why it left a question to you (nil when there's nothing to say).
    @Published var autoStatus: String?
    @Published var shortcutProblems: [String] = []

    // MARK: - Internal state
    private var timer: Timer?
    private var captureTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var generation = 0
    private var latestFrame: Frame?
    private var lastThumbnail: Thumbnail?
    private var changePendingSince: Date?
    private var analyzingLines: [String]?
    private var unreadableTries = 0
    private var retryAfter = Date.distantPast
    private var lastPermissionCheck = Date.distantPast
    private var registered: [HotKeys.Shortcut] = []
    private var autoTask: Task<Void, Never>?
    private var autoRunID = 0
    private var autoTyping = false
    /// True while Auto mode clicks and types: the screen changes then are its own doing.
    private var autoActing = false
    /// Until when the screen is looked at every 0.4 s instead of every capture interval.
    private var quickLooksUntil = Date.distantPast
    private var autoSubmittedID: HistoryID?
    /// What the last Auto run decided, step by step (for the self-test report).
    private(set) var autoTrace: [String] = []
    /// The screenshot the last Auto run clicked on (for the self-test report).
    private(set) var autoTraceImage: CGImage?
    /// Recently solved questions, so going back to one doesn't ask Claude again.
    private var recent: [Current] = []

    /// Changes inside these show up in every view that watches the assistant.
    private var forwarding: [AnyCancellable] = []

    init(preferences: Preferences) {
        self.preferences = preferences
        forwarding = [preferences.objectWillChange, typer.objectWillChange, sheet.objectWillChange, history.objectWillChange]
            .map { $0.sink { [weak self] _ in self?.objectWillChange.send() } }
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
            claudeProblem = (preferences.model.hasPrefix(Ollama.prefix) ? nil : await ClaudeCLI.checkSetup()?.message)
            await refreshWindows()
            resumeLastWindow()
        }
    }

    func shutdown() {
        cancelAuto()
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
        // Right after Auto mode clicked Next Problem, look often so the new question is read sooner.
        let interval = Date() < quickLooksUntil ? 0.4 : preferences.captureInterval
        if let lastCapture, Date().timeIntervalSince(lastCapture) < interval { return }
        lastCapture = Date()
        captureTask = Task {
            await captureAndHandle()
            captureTask = nil
        }
    }

    // MARK: - Choosing the window

    func refreshWindows() async {
        do {
            availableWindows = try await WindowCapture.listWindows(site: preferences.site)
            captureProblem = nil
        } catch let error as CaptureError {
            captureProblem = error.message
            if error == .noPermission { hasScreenRecording = false }
        } catch {
            captureProblem = error.localizedDescription
        }
    }

    func choose(_ window: CaptureWindow) {
        cancelAuto()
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
        UserDefaults.standard.set([window.appName, window.title], forKey: preferences.site.lastWindowKey)
    }

    func stopWatching() {
        cancelAuto()
        generation += 1
        analysisTask?.cancel()
        watched = nil
        preview = nil
        activity = .noWindow
        UserDefaults.standard.removeObject(forKey: preferences.site.lastWindowKey)
    }

    /// Picks the tab's window by itself: the one watched last time, or the only window of that site open.
    private func resumeLastWindow() {
        guard watched == nil, let window = windowToResume(for: preferences.site, useSaved: preferences.resumeOnLaunch) else { return }
        choose(window)
    }

    private func windowToResume(for site: Site, useSaved: Bool) -> CaptureWindow? {
        if useSaved, let saved = UserDefaults.standard.stringArray(forKey: site.lastWindowKey), saved.count == 2,
           let match = availableWindows.first(where: { $0.appName == saved[0] && $0.title == saved[1] })
            ?? availableWindows.first(where: { $0.appName == saved[0] && $0.looks(like: site) }) {
            return match
        }
        let matching = availableWindows.filter { $0.looks(like: site) }
        return matching.count == 1 ? matching[0] : nil
    }

    // MARK: - The DeltaMath and Positive Physics tabs

    private struct SavedTab {
        var watched: CaptureWindow?
        var current: Current?
        var recent: [Current]
        var preview: NSImage?
    }
    /// Each tab keeps its own window and question while the other tab is in front.
    private var savedTabs: [Site: SavedTab] = [:]

    func switchSite(_ site: Site) {
        guard site != preferences.site else { return }
        savedTabs[preferences.site] = SavedTab(watched: watched, current: current, recent: recent, preview: preview)
        // Stop everything on the old tab first.
        cancelAuto()
        generation += 1
        analysisTask?.cancel()
        analysisTask = nil
        analyzingLines = nil
        typer.reset()
        watched = nil
        current = nil
        recent = []
        preview = nil
        shownHistoryID = nil
        autoStatus = nil
        notice = nil
        activity = .noWindow
        preferences.site = site
        let saved = savedTabs[site]
        Task {
            await refreshWindows()
            guard preferences.site == site, watched == nil else { return }
            let window = saved?.watched.flatMap { old in availableWindows.first { $0.windowID == old.windowID } }
                ?? windowToResume(for: site, useSaved: true)
            guard let window else {
                showingWindowPicker = true
                return
            }
            choose(window)
            if let saved, saved.watched?.windowID == window.windowID {
                current = saved.current
                recent = saved.recent
                preview = saved.preview
            }
        }
    }

    /// Opens or leaves the Physical tab. Watching the site waits while you're on it.
    func setPhysicalTab(_ on: Bool) {
        guard on != physicalTab else { return }
        physicalTab = on
        if on {
            if watched != nil, !isPaused { togglePause(); pausedForPhysical = true }
        } else {
            if pausedForPhysical, isPaused { togglePause() }
            pausedForPhysical = false
        }
    }

    func togglePause() {
        guard watched != nil else { return }
        isPaused.toggle()
        if isPaused {
            cancelAuto()
            activity = .paused
        } else {
            activity = analysisTask == nil ? .watching : activity
            lastCapture = nil
            startAutoIfReady()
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
            if frame.window != watched { watched = frame.window }   // a new title or place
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
            ?? availableWindows.first(where: { $0.pid == old.pid && $0.looks(like: preferences.site) }) {
            watched = replacement
            captureProblem = nil
        }
    }

    private func handle(_ frame: Frame) async {
        guard let thumbnail = frame.thumbnail else { return }
        // The app is typing or clicking: those changes are its own, not a new question.
        if typer.state.isWorking || autoActing {
            lastThumbnail = thumbnail
            changePendingSince = nil
            return
        }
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
        if continueToNextSection(lines) { return }      // a finished section: Auto mode clicks Next Section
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
        if current.historyID != nil && current.historyID == autoSubmittedID {
            autoStatus = feedback == .accepted ? "Submitted. DeltaMath accepted it." : "Submitted. DeltaMath marked it wrong."
        }
        if let item = history.item(current.historyID) {
            item.feedback = feedback.rawValue
            history.changed()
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
            if frame.window.windowID == watched?.windowID && frame.window != watched { watched = frame.window }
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
                      sizes: preferences.captureSizes, site: preferences.site)
    }

    private func startAnalysis(_ frame: Frame, lines: [String], force: Bool = false, retry: Retry? = nil) {
        cancelAuto()   // a new question: never type the old answer into it
        analysisTask?.cancel()
        generation += 1
        let mine = generation
        analyzingLines = lines
        analysisStarted = Date()
        notice = nil
        activity = .analyzing("Reading the question…")
        let settings = solveSettings
        let title = frame.window.title
        let closerViews = unreadableTries > 0   // the first look said it was unclear: send close-ups too
        analysisTask = Task {
            do {
                let solution = try await SolveEngine.solve(full: frame.full, overview: frame.overview, windowTitle: title,
                                                           settings: settings, closerViews: closerViews,
                                                           note: retry?.note) { [weak self] step in
                    Task { @MainActor in
                        if self?.generation == mine { self?.activity = .analyzing(step) }
                    }
                }
                guard mine == generation else { return }
                finish(solution, frame: frame, lines: lines, force: force, retry: retry)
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

    private func finish(_ solution: Solution, frame: Frame, lines: [String], force: Bool, retry: Retry? = nil) {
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
            startAutoIfReady()   // a second look at the same question stopped Auto mode; carry on
            return
        }

        if let previous = current, previous.solution != nil { remember(previous) }
        var next = anchor
        next.solution = solution
        let item = HistoryEntry(solution: solution, windowTitle: frame.window.label, site: preferences.site)
        history.add(item, thumbnail: ImageTools.historyThumbnail(frame.overview))
        next.historyID = item.id
        next.retries = retry?.count ?? 0
        if let retry, preferences.site == .positivePhysics, retry.previous.boxes.count == analysis.boxes.count {
            next.unchanged = Set(zip(retry.previous.boxes, analysis.boxes).enumerated()
                .filter { Verifier.answersMatch($0.element.0, $0.element.1) }.map(\.offset))
        }
        current = next
        shownHistoryID = nil
        typer.reset()
        activity = isPaused ? .paused : .watching
        autoStatus = nil
        if let retry, retry.previous.boxes.count != analysis.boxes.count {
            // Typing goes box by box from the first, so a shorter list would put answers in the wrong boxes.
            autoStatus = "Solved again, but it listed \(analysis.boxes.count) boxes instead of \(retry.previous.boxes.count), so this one is left to you."
            current?.entered = true
            return
        }
        if let retry, Self.sameAnswers(retry.previous, analysis) {
            // Nothing to change: typing the same answers again won't help.
            autoStatus = "Looked again but got the same answers, so this one is left to you."
            current?.entered = true
            return
        }
        if retry != nil { autoStatus = "Solved again. Putting in the new answers…" }
        startAutoIfReady()
    }

    /// Exactly the same thing typed in every box (or the same choices). Written the same
    /// way, too: 3/2 and 1.5 are different answers when the site wants a decimal.
    static func sameAnswers(_ a: Analysis, _ b: Analysis) -> Bool {
        guard a.boxes.count == b.boxes.count else { return false }
        return zip(a.boxes, b.boxes).allSatisfy { Latex.normalized($0.answerLatex) == Latex.normalized($1.answerLatex) }
            && Set(a.correctChoices.map(\.label)) == Set(b.correctChoices.map(\.label))
    }

    /// Auto mode, after the site marked the answer wrong: solve the page again (the
    /// screenshot now shows what was marked, maybe the right answer), then the new
    /// solution is put in and submitted like any other. At most 2 more tries per question.
    /// False if it won't try again.
    private func retryAfterWrong(_ what: String) async -> Bool {
        guard preferences.autoMode, !isPaused, let current, let solution = current.solution, current.retries < 2,
              solution.analysis.answerKind != .selectAll,   // clicking a checked box again would uncheck it
              let window = watched,
              let frame = try? await WindowCapture.capture(window.windowID, sizes: preferences.captureSizes),
              self.current?.historyID == current.historyID else { return false }
        let analysis = solution.analysis
        let given = analysis.boxes.isEmpty
            ? "choice " + analysis.correctChoices.map(\.label).joined(separator: ", ")
            : analysis.boxes.enumerated().map { "box \($0.offset + 1): \($0.element.answerLatex)" }.joined(separator: "; ")
        let note = """
        This page was already answered and submitted, and \(preferences.site.name) marked it wrong (\(what)). \
        The answers given were: \(given). Look at the page again: it may mark which answers are wrong \
        (red), show the correct answer, or explain the mistake. Find what was wrong and fix it.
        List ALL \(analysis.boxes.isEmpty ? "the choices" : "\(analysis.boxes.count) boxes") again, \
        in the same screen order as before, with the same kinds and places: the fixed answers and the ones that \
        were right. Never list only the changed ones.
        """
        let lines = await ScreenReader.lines(in: frame.full)
        autoStatus = "Marked wrong. Solving it again (try \(current.retries + 2))…"
        latestFrame = frame
        lastThumbnail = frame.thumbnail
        startAnalysis(frame, lines: lines, force: true,
                      retry: Retry(note: note, count: current.retries + 1, previous: analysis))
        return true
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
        if let item = history.item(shownHistoryID) {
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
    func enterAnswer(confirmed: Bool = false, lookedAgain: Bool = false) {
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
        guard let watched else {
            notice = "Choose the \(preferences.site.name) window first."
            return
        }
        guard let target = WindowMatch.axWindow(for: watched) else {
            guard !lookedAgain else {
                notice = "Can't find the \(preferences.site.name) window to type into. Is it minimized?"
                return
            }
            // Most likely full screen on another Space: switch to it, then look again once.
            NSRunningApplication(processIdentifier: watched.pid)?.bringForward()
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                enterAnswer(confirmed: true, lookedAgain: true)   // already confirmed if it had to be
            }
            return
        }
        notice = nil
        let historyID = current?.historyID
        var settings = preferences.entrySettings
        let submit = preferences.autoMode && settings.readBack   // Auto mode: Enter Answer submits too
        settings.submitsAfter = submit
        if preferences.site == .positivePhysics {
            // A worksheet: click into the first box, then Tab through every box and dropdown in order.
            Task { [weak self] in
                guard let self else { return }
                if NSApp.isActive { Windows.bringToFront(target); try? await Task.sleep(for: .milliseconds(500)) }
                guard let point = AutoRules.boxPoint(solution, 0), let look = await self.autoLook(watched), let window = look.window,
                      let onScreen = AutoRules.screenPoint(point, drawn: look.drawn, window: window),
                      Windows.check(target) == .ready else {
                    self.notice = "Can't find the first box on the page. Click into it, then press Enter Answer."
                    return
                }
                await Mouse.click(at: onScreen)
                try? await Task.sleep(for: .milliseconds(300))
                self.startTyping(solution, target: target, watched: watched, historyID: historyID, settings: settings,
                                 submit: submit, startAt: 0)
            }
            return
        }
        let hasDropdowns = solution.analysis.boxes.contains(where: \.isDropdown)
        if hasDropdowns, !typer.state.isWorking {
            // Dropdowns are picked by clicking, then the typing starts in the first box you type into.
            Task { [weak self] in
                guard let self, let historyID else { return }
                if NSApp.isActive { Windows.bringToFront(target); try? await Task.sleep(for: .milliseconds(500)) }
                self.autoActing = true
                defer { self.autoActing = false }
                self.autoStatus = "Setting the dropdowns…"
                guard await self.setDropdowns(solution, target: target, watched: watched,
                                              stillOn: { self.current?.historyID == historyID }) else { return }
                guard let first = AutoRules.firstTypedIndex(solution) else {
                    self.markEntered(historyID)
                    self.autoStatus = submit ? nil : "Dropdowns set. Look them over, then submit."
                    if submit { await self.autoSubmit(target: target, watched: watched, historyID: historyID, runID: self.autoRunID) }
                    return
                }
                if let point = AutoRules.boxPoint(solution, first), let look = await self.autoLook(watched), let window = look.window,
                   let onScreen = AutoRules.screenPoint(point, drawn: look.drawn, window: window) {
                    await Mouse.click(at: onScreen)
                    try? await Task.sleep(for: .milliseconds(300))
                }
                self.autoStatus = nil
                self.startTyping(solution, target: target, watched: watched, historyID: historyID, settings: settings,
                                 submit: submit, startAt: first)
            }
            return
        }
        startTyping(solution, target: target, watched: watched, historyID: historyID, settings: settings, submit: submit, startAt: nil)
    }

    private func startTyping(_ solution: Solution, target: WindowInfo, watched: CaptureWindow, historyID: HistoryID?,
                             settings: EntrySettings, submit: Bool, startAt: Int?) {
        typer.pickDropdown = preferences.site == .positivePhysics ? dropdownPicker(solution, target: target) : nil
        typer.leaveAsIs = []
        typer.enter(solution.analysis.boxes, into: target, settings: settings,
                    bringToFront: startAt == nil && NSApp.isActive, startAt: startAt) { [weak self] typer in
            guard let self, case .finished = typer.state else { return }
            self.markEntered(historyID)
            guard let historyID else { return }
            if submit && typer.entries.allSatisfy({ $0.matched == true }) {
                self.cancelAuto()
                self.autoRunID += 1
                let runID = self.autoRunID
                self.autoTask = Task { [weak self] in
                    if self?.preferences.site == .positivePhysics {
                        await self?.checkAnswers(target: target, watched: watched, historyID: historyID, runID: runID)
                    } else {
                        await self?.autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
                    }
                    if self?.autoRunID == runID { self?.autoTask = nil }
                }
            } else {
                Task { [weak self] in await self?.refreshAnchor(watched, historyID) }
            }
        }
    }

    /// After typing: the screen with the answers in it becomes the question's
    /// reference, so the typed answers don't look like a new question.
    private func refreshAnchor(_ watched: CaptureWindow, _ historyID: HistoryID) async {
        guard let look = await autoLook(watched), current?.historyID == historyID else { return }
        current?.anchorLines = look.lines
        current?.anchorThumbnail = look.frame.thumbnail
    }

    private func markEntered(_ historyID: HistoryID?) {
        guard current?.historyID == historyID else { return }
        current?.entered = true
        if let item = history.item(historyID) {
            item.entered = true
            history.changed()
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
            (preferences.autoShortcut, "Auto Mode On / Off", { [weak self] in self?.toggleAutoMode() }),
        ]
        for (shortcut, name, action) in wanted {
            if HotKeys.shared.register(shortcut, action: action) {
                registered.append(shortcut)
            } else {
                shortcutProblems.append("\(ShortcutText.describe(shortcut)) (\(name)) is taken by another app.")
            }
        }
    }

    // MARK: - Auto mode
    //
    //  With Auto mode on, a verified answer is typed and submitted without you
    //  pressing anything:
    //    1. waits until the DeltaMath window is in front and you've stopped typing
    //       and clicking for a moment,
    //    2. takes a fresh look: still the same question, and one Submit Answer
    //       button on screen (otherwise it stops before typing anything),
    //    3. clicks into the first box where both solves saw it (only if the page
    //       hasn't moved since it was solved),
    //    4. types and reads back every box (AnswerTyper, the same as Enter Answer;
    //       it stops if the cursor isn't in an answer box),
    //    5. finds Submit Answer again and clicks it.
    //  A new question, pausing, or turning Auto mode off stops it at once; Esc
    //  stops the typing. Answers that aren't verified are left to you.

    /// Turns Auto mode on or off (the toolbar switch, Settings, the Watch menu, the shortcut).
    func setAutoMode(_ on: Bool) {
        preferences.autoMode = on
        cancelAuto()
        autoStatus = nil
        guard on else { return }
        startAutoIfReady()
        if autoStatus == nil && autoTask == nil {
            autoStatus = "On: the next verified answer will be typed and submitted."
        }
    }

    func toggleAutoMode() { setAutoMode(!preferences.autoMode) }

    /// Reset: for when it seems stuck. Stops everything (Auto mode run, typing, solving,
    /// a hung screenshot), forgets the question, finds the window again, and reads and
    /// solves the page from the top. Auto mode stays as it is.
    func reset() {
        cancelAuto()
        typer.reset()
        captureTask?.cancel()
        captureTask = nil
        autoActing = false     // a run that never finished could leave these on,
        autoTyping = false     // and then every screenshot would be skipped
        autoSubmittedID = nil
        autoTrace = []
        autoStatus = nil
        notice = nil
        needsEntryConfirmation = false
        quickLooksUntil = .distantPast
        let old = watched
        Task {
            claudeProblem = (preferences.model.hasPrefix(Ollama.prefix) ? nil : await ClaudeCLI.checkSetup()?.message)
            await refreshWindows()
            let window = old.flatMap { old in
                availableWindows.first { $0.windowID == old.windowID }
                    ?? availableWindows.first { $0.pid == old.pid && $0.title == old.title }
            } ?? windowToResume(for: preferences.site, useSaved: true)
            guard let window else {
                stopWatching()
                showingWindowPicker = true
                return
            }
            choose(window)   // clears the question and takes a fresh look right away
            notice = "Reset. Reading the page again from the top."
        }
    }

    private func cancelAuto() {
        autoRunID += 1
        autoTask?.cancel()
        autoTask = nil
        if autoTyping { typer.stop() }
    }

    private func startAutoIfReady() {
        guard preferences.autoMode, autoTask == nil, !typer.state.isWorking, !isPaused,
              let current, let solution = current.solution, let historyID = current.historyID else { return }
        if case .skip(let reason) = AutoRules.decision(for: solution, entered: current.entered, feedback: current.feedback) {
            autoStatus = reason
            return
        }
        guard hasAccessibility else {
            autoStatus = "Auto mode needs the Accessibility permission (see the setup screen)."
            return
        }
        autoRunID += 1
        let runID = autoRunID
        autoTask = Task { [weak self] in
            await self?.autoRun(solution, historyID: historyID, runID: runID)
            if self?.autoRunID == runID { self?.autoTask = nil }
        }
    }

    private func autoRun(_ solution: Solution, historyID: HistoryID, runID: Int) async {
        func stillOn() -> Bool {
            !Task.isCancelled && autoRunID == runID && preferences.autoMode && !isPaused && current?.historyID == historyID
        }

        // 1. DeltaMath in front, and you're not typing or clicking.
        var found: WindowInfo?
        while stillOn() {
            if let watched, let window = WindowMatch.axWindow(for: watched) {
                if Windows.check(window) != .ready {
                    autoStatus = "Waiting for the \(preferences.site.name) window to be in front."
                } else if Mouse.secondsSinceInput < 1.5 {
                    autoStatus = "Waiting for you to stop typing and clicking."
                } else {
                    found = window
                    break
                }
            } else if captureProblem != nil {
                autoStatus = "Can't see the \(preferences.site.name) window: \(captureProblem ?? "")"
            } else {
                // It's there (the screenshots work) but not in view: another Space or full screen.
                autoStatus = "Waiting for the \(preferences.site.name) window to be in front."
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard stillOn(), let target = found, let watched else { return }

        // 2. A fresh look before touching anything.
        autoStatus = "Checking the page…"
        guard let look = await autoLook(watched), stillOn() else { return }
        autoTraceImage = look.frame.overview
        guard showsSolvedQuestion(look.lines) else {
            let anchor = QuestionTracker.significantLines(current?.anchorLines ?? [])
            autoTrace = ["missing now: \(QuestionTracker.missingLines(anchor: anchor, now: QuestionTracker.significantLines(look.lines)).sorted())",
                         "on screen now: \(look.lines)"]
            autoStatus = "Stopped: the screen shows a different question now."
            return
        }
        guard AutoRules.submitButton(in: look.texts) != nil else {
            autoStatus = "Stopped before typing: can't see one Submit Answer button. Scroll so it shows, then press \(ShortcutText.describe(preferences.enterShortcut))."
            return
        }

        // 3. Into the first box, where both solves saw it, if the page is where it was.
        autoActing = true
        defer { autoActing = false }
        let point = AutoRules.firstBoxPoint(solution)
        // (Positive Physics: its simulation may be playing, so only a scroll counts as moved.)
        let moved = pageMoved(since: current?.anchorThumbnail, now: look.frame.thumbnail,
                              limit: preferences.site == .positivePhysics ? 0.2 : 0.03)
        autoTraceImage = look.frame.overview
        autoTrace = ["box (both solves): \(point.map { "\($0.x), \($0.y)" } ?? "they don't agree or didn't say")",
                     "page moved since solving: \(moved)",
                     "window frame \(look.frame.window.frame), on screen \(look.window.map { "\($0)" } ?? "unclear"), drawn part \(look.drawn)"]
        // Positive Physics: into the first box, then Tab through the whole worksheet, then Check Answers.
        if preferences.site == .positivePhysics {
            guard !moved, let window = look.window, let first = AutoRules.boxPoint(solution, 0),
                  let onScreen = AutoRules.screenPoint(first, drawn: look.drawn, window: window) else {
                autoStatus = "Stopped: the page moved since it was solved, so the first box can't be found. Press \(ShortcutText.describe(preferences.analyzeShortcut)) to solve it again."
                return
            }
            guard Windows.check(target) == .ready else { autoStatus = "Stopped: Positive Physics isn't in front."; return }
            autoTrace.append("first box at \(onScreen)")
            await Mouse.click(at: onScreen)
            try? await Task.sleep(for: .milliseconds(300))
            guard stillOn() else { return }
            autoStatus = "Filling in the worksheet…"
            let filled = await autoType(solution.analysis.boxes, into: target, startAt: 0,
                                        picker: dropdownPicker(solution, target: target),
                                        leaveAsIs: current?.unchanged ?? [])
            guard stillOn() else { return }
            guard filled else {
                autoStatus = "Stopped before checking (see above). Check Answers wasn't pressed."
                return
            }
            markEntered(historyID)
            await checkAnswers(target: target, watched: watched, historyID: historyID, runID: runID)
            return
        }

        // Multiple choice: click the correct choice(s), then submit.
        if solution.analysis.boxes.isEmpty {
            guard !moved, let window = look.window else {
                autoStatus = "Stopped: the page moved since it was solved. Press \(ShortcutText.describe(preferences.analyzeShortcut)) to solve it again."
                return
            }
            for choice in solution.analysis.correctChoices {
                guard let position = choice.position, let onScreen = AutoRules.screenPoint(position, drawn: look.drawn, window: window),
                      Windows.check(target) == .ready else {
                    autoStatus = "Stopped: couldn't click choice \(choice.label)."
                    return
                }
                autoTrace.append("choice \(choice.label) at \(onScreen)")
                await Mouse.click(at: onScreen)
                try? await Task.sleep(for: .milliseconds(300))
            }
            markEntered(historyID)
            await autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
            return
        }

        // Dropdowns first: open each one, read its real choices, click the answer.
        if solution.analysis.boxes.contains(where: \.isDropdown) {
            guard !moved else {
                autoStatus = "Stopped: the page moved since it was solved, so the dropdowns can't be found. Press \(ShortcutText.describe(preferences.analyzeShortcut)) to solve it again."
                return
            }
            autoStatus = "Setting the dropdowns…"
            guard await setDropdowns(solution, target: target, watched: watched, stillOn: stillOn) else { return }
        }
        guard let firstTyped = AutoRules.firstTypedIndex(solution) else {
            // Only dropdowns: nothing to type.
            markEntered(historyID)
            await autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
            return
        }
        if let point, !moved, let window = look.window, let onScreen = AutoRules.screenPoint(point, drawn: look.drawn, window: window) {
            guard Windows.check(target) == .ready else { autoStatus = "Stopped: DeltaMath isn't in front."; return }
            autoTrace.append("clicked at \(onScreen)")
            await Mouse.click(at: onScreen)
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard stillOn() else { return }

        // 4. Type and read back.
        autoStatus = "Typing the answer…"
        let typed = await autoType(solution.analysis.boxes, into: target, startAt: firstTyped)
        guard stillOn() else { return }
        guard typed else {
            autoStatus = "Stopped before submitting (see above). Nothing was submitted."
            return
        }
        markEntered(historyID)

        // 5. Submit.
        await autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
    }

    private func autoStillOn(_ runID: Int, _ historyID: HistoryID) -> Bool {
        !Task.isCancelled && autoRunID == runID && preferences.autoMode && !isPaused && current?.historyID == historyID
    }

    /// Clicks Submit Answer (twice: once more to make sure) after every box was typed
    /// and read back right, then reads Correct / Incorrect off the page.
    private func autoSubmit(target: WindowInfo, watched: CaptureWindow, historyID: HistoryID, runID: Int) async {
        autoActing = true
        defer { autoActing = false }
        autoStatus = "Submitting…"
        guard let after = await autoLook(watched), autoStillOn(runID, historyID) else { return }
        // The screen with your answers in it is the question from now on: a box that
        // now reads "x = 3" isn't a new question.
        current?.anchorLines = after.lines
        current?.anchorThumbnail = after.frame.thumbnail
        guard let button = AutoRules.submitButton(in: after.texts), let window = after.window,
              let buttonOnScreen = AutoRules.screenPoint(CGPoint(x: button.midX, y: button.midY), drawn: after.drawn, window: window) else {
            autoStatus = "Typed and checked, but not submitted: can't see one Submit Answer button. Press it yourself."
            return
        }
        guard Windows.check(target) == .ready else {
            autoStatus = "Typed and checked, but not submitted: DeltaMath isn't in front."
            return
        }
        autoTrace.append("Submit Answer at \(buttonOnScreen)")
        await Mouse.click(at: buttonOnScreen)
        autoSubmittedID = historyID
        autoStatus = "Clicked Submit Answer…"

        // Then, in the usual order: Yes on "Verify Solution: Are you sure…?", Correct or
        // Incorrect, then Next Problem (or Next Section). The screen is read every 0.6 s
        // and whatever is showing gets its click; a wrong answer stops here for you to see.
        let started = Date()
        var yesClickedAt: Date?
        var submittedAgain = false
        var reacted = false
        var lastTexts: [ScreenText] = []
        while Date().timeIntervalSince(started) < 14 {
            try? await Task.sleep(for: .milliseconds(600))
            guard autoStillOn(runID, historyID), let look = await autoLook(watched), var question = current else { return }
            lastTexts = QuestionTracker.withoutBrowserBars(look.texts)
            autoTraceImage = look.frame.overview
            let dialogWords = look.texts.filter {
                let line = $0.text.lowercased()
                return ["yes", "no", "verify", "sure", "confirm"].contains { line.contains($0) }
            }
            if !dialogWords.isEmpty, autoTrace.filter({ $0.hasPrefix("dialog words") }).count < 3 {
                autoTrace.append("dialog words \(Int(Date().timeIntervalSince(started)))s: \(dialogWords.map { "\($0.text)@\(String(format: "%.2f,%.2f", $0.box.midX, $0.box.midY))" })")
            }
            if !QuestionTracker.addedLines(anchor: after.lines, now: look.lines).isEmpty { reacted = true }
            guard Windows.check(target) == .ready else {
                autoStatus = "Waiting for the DeltaMath window to be in front to finish submitting."
                continue
            }
            func click(_ box: CGRect, _ name: String) async -> Bool {
                guard let window = look.window,
                      let point = AutoRules.screenPoint(CGPoint(x: box.midX, y: box.midY), drawn: look.drawn, window: window) else { return false }
                autoTrace.append("\(name) at \(point)")
                await Mouse.click(at: point)
                return true
            }

            // 1. "Verify Solution: Are you sure you want to submit this answer?" → Yes.
            //    Its small Yes button is often too small to read; then read that part again zoomed in.
            var yesButton = AutoRules.yesButton(in: look.texts)
            if yesButton == nil, let area = AutoRules.confirmButtonsArea(in: look.texts) {
                let zoomed = await ScreenReader.texts(in: look.frame.full, region: area)
                yesButton = AutoRules.yesButton(in: look.texts + zoomed)
                if autoTrace.filter({ $0.hasPrefix("zoomed") }).count < 2 {
                    autoTrace.append("zoomed into \(area): \(zoomed.map(\.text).filter { $0.count <= 30 })")
                }
            }
            if let yes = yesButton {
                if await click(yes, "Yes") {
                    yesClickedAt = Date()
                    autoStatus = "Clicked Yes…"
                }
                continue
            }

            // 2. Marked right or wrong? (noticeFeedback says which in the status.)
            noticeFeedback(look.lines, in: &question)
            current = question
            if question.feedback == .rejected {
                // Another try allowed (Submit Answer still there)? Solve it again and put in the new answer.
                if AutoRules.submitButton(in: look.texts) != nil, await retryAfterWrong("DeltaMath said it's incorrect") { return }
                // No second try here: on to the next problem after a moment.
                try? await Task.sleep(for: .seconds(1.5))
                guard autoStillOn(runID, historyID), let now = await autoLook(watched),
                      let next = AutoRules.nextProblemButton(in: now.texts), let window = now.window,
                      let point = AutoRules.screenPoint(CGPoint(x: next.midX, y: next.midY), drawn: now.drawn, window: window),
                      Windows.check(target) == .ready else {
                    autoStatus = "Marked wrong, and no second try. Press Next Problem to go on."
                    return
                }
                autoTrace.append("Next (after wrong) at \(point)")
                await Mouse.click(at: point)
                autoStatus = "Marked wrong (no second try here), so on to the next one."
                quickLooksUntil = Date().addingTimeInterval(10)
                lastCapture = nil
                return
            }

            // 3. Next Problem / Next Section: once it's marked right, or a moment after Yes
            //    when the result's wording wasn't recognized (and nothing said it was wrong).
            let afterYes = yesClickedAt.map { Date().timeIntervalSince($0) > 1.2 } ?? false
            if question.feedback == .accepted || afterYes, let next = AutoRules.nextProblemButton(in: look.texts) {
                if await click(next, "Next") {
                    autoStatus = question.feedback == .accepted ? "Correct. On to the next one." : "Submitted. On to the next one."
                    quickLooksUntil = Date().addingTimeInterval(10)
                    lastCapture = nil
                    return
                }
            }

            // 4. No "Are you sure" box and nothing marked after a few seconds: Submit once more.
            if yesClickedAt == nil && !submittedAgain && question.feedback == nil && Date().timeIntervalSince(started) > 3,
               let again = AutoRules.secondSubmitButton(in: look.texts) {
                submittedAgain = await click(again, "Submit again")
            }
        }
        // Say what was on screen, so a button with other words can be added.
        let seen = lastTexts.map(\.text).filter { $0.split(separator: " ").count <= 3 && $0.count <= 24 }.prefix(12)
        let saw = seen.isEmpty ? "" : " Buttons/words seen: \(seen.joined(separator: " · "))."
        if current?.feedback == .accepted {
            autoStatus = "Correct. Couldn't see a Next Problem or Next Section button; press it to go on.\(saw)"
        } else if yesClickedAt == nil && reacted {
            autoStatus = "Clicked Submit Answer, but couldn't find the Yes button.\(saw)"
        } else if reacted || yesClickedAt != nil {
            autoStatus = "Submitted. Couldn't tell if it was right; press Next Problem to go on.\(saw)"
        } else {
            autoStatus = "Clicked Submit Answer, but the page didn't change. Check it and press Submit yourself.\(saw)"
            autoSubmittedID = nil
        }
    }

    /// A page with a Next Section button and no question (a section is done): with
    /// Auto mode on, click it without asking Claude. True if it's handling it.
    private func continueToNextSection(_ lines: [String]) -> Bool {
        guard preferences.autoMode, !isPaused, autoTask == nil, let watched else { return false }
        let words = lines.map { $0.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") }
        guard words.contains("next section"), !words.contains("submit answer") else { return false }
        autoTask = Task { [weak self] in
            guard let self else { return }
            defer { self.autoTask = nil }
            // Same care as typing: DeltaMath in front, and you're not using the keyboard or mouse.
            for _ in 0..<40 {
                if let window = WindowMatch.axWindow(for: watched), Windows.check(window) == .ready, Mouse.secondsSinceInput > 1 {
                    guard let look = await self.autoLook(watched), let box = AutoRules.nextProblemButton(in: look.texts),
                          let screen = look.window,
                          let point = AutoRules.screenPoint(CGPoint(x: box.midX, y: box.midY), drawn: look.drawn, window: screen),
                          Windows.check(window) == .ready else { return }
                    self.autoTrace.append("Next Section at \(point)")
                    await Mouse.click(at: point)
                    self.autoStatus = "Section done. On to the next section."
                    self.quickLooksUntil = Date().addingTimeInterval(10)
                    self.lastCapture = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return true
    }

    /// Sets every dropdown: clicks it open, reads the menu's real choices off the
    /// screen, clicks the one with the answer's words, and checks the dropdown shows
    /// it. If the answer isn't one of the choices, it closes the menu and stops.
    private func setDropdowns(_ solution: Solution, target: WindowInfo, watched: CaptureWindow,
                              stillOn: () -> Bool) async -> Bool {
        let keyboard = Keyboard()
        for (index, box) in solution.analysis.boxes.enumerated() where box.isDropdown {
            guard let position = AutoRules.boxPoint(solution, index) else {
                autoStatus = "Stopped: Claude didn't say where the dropdown for \(box.answerLatex) is."
                return false
            }
            guard stillOn(), let look = await autoLook(watched), let window = look.window,
                  let point = AutoRules.screenPoint(position, drawn: look.drawn, window: window) else { return false }
            if AutoRules.choiceShown(box.answerLatex, near: position, in: look.texts) {
                autoTrace.append("dropdown \(index + 1) already shows \(box.answerLatex)")
                continue
            }
            guard Windows.check(target) == .ready else { autoStatus = "Stopped: DeltaMath isn't in front."; return false }
            autoTrace.append("dropdown \(index + 1) at \(point)")
            await Mouse.click(at: point)   // opens its menu
            try? await Task.sleep(for: .milliseconds(500))
            guard let menu = await menuPicture(around: point) else {
                keyboard.pressKey(CGKeyCode(kVK_Escape))
                autoStatus = "Stopped: couldn't see the dropdown's choices. Pick \(box.answerLatex) yourself."
                return false
            }
            guard let pick = AutoRules.option(matching: box.answerLatex, in: menu.texts) else {
                keyboard.pressKey(CGKeyCode(kVK_Escape))
                let choices = AutoRules.menuChoices(menu.texts).prefix(8).joined(separator: ", ")
                autoStatus = "Stopped: the answer was \(box.answerLatex), but the dropdown's choices are: \(choices.isEmpty ? "(couldn't read them)" : choices). Pick one yourself."
                return false
            }
            let choicePoint = CGPoint(x: menu.area.minX + pick.midX * menu.area.width,
                                      y: menu.area.minY + pick.midY * menu.area.height)
            autoTrace.append("picked \(box.answerLatex) at \(choicePoint)")
            await Mouse.click(at: choicePoint)
            try? await Task.sleep(for: .milliseconds(500))
            guard let after = await autoLook(watched), AutoRules.choiceShown(box.answerLatex, near: position, in: after.texts) else {
                if let after = await autoLook(watched) {
                    autoTraceImage = after.frame.overview
                    let near = after.texts.filter { abs($0.box.midX - position.x) <= 0.2 && abs($0.box.midY - position.y) <= 0.08 }
                    autoTrace.append("dropdown at \(position); text near it now: \(near.map { "\($0.text)@\(String(format: "%.3f,%.3f", $0.box.midX, $0.box.midY))" })")
                }
                autoStatus = "Stopped: clicked \(box.answerLatex) in the dropdown, but it doesn't show it. Check it yourself."
                return false
            }
        }
        return true
    }

    /// A picture of the screen itself around a point, with its text. An open
    /// dropdown menu is a window of its own, so it isn't in the window's screenshots.
    private func menuPicture(around point: CGPoint) async -> (area: CGRect, texts: [ScreenText])? {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let screens = NSScreen.screens.map {
            CGRect(x: $0.frame.minX, y: mainHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
        }
        guard let screen = screens.first(where: { $0.contains(point) }) else { return nil }
        let area = CGRect(x: point.x - 280, y: point.y - 320, width: 600, height: 640).intersection(screen).integral
        guard !area.isEmpty, #available(macOS 15.2, *),
              let image = try? await SCScreenshotManager.captureImage(in: area) else { return nil }
        return (area, await ScreenReader.texts(in: image))
    }

    // MARK: - Positive Physics

    /// Clicks Check Answers once (after every box was typed and read back right and
    /// every dropdown picked), then says what the page shows.
    private func checkAnswers(target: WindowInfo, watched: CaptureWindow, historyID: HistoryID, runID: Int) async {
        autoActing = true
        defer { autoActing = false }
        autoStatus = "Checking answers…"
        guard let after = await autoLook(watched), autoStillOn(runID, historyID) else { return }
        current?.anchorLines = after.lines   // the filled-in page is the question from now on
        current?.anchorThumbnail = after.frame.thumbnail
        guard let button = AutoRules.submitButton(in: after.texts), let window = after.window,
              let point = AutoRules.screenPoint(CGPoint(x: button.midX, y: button.midY), drawn: after.drawn, window: window) else {
            autoStatus = "Filled in, but not checked: can't see one Check Answers button. Press it yourself."
            return
        }
        guard Windows.check(target) == .ready else {
            autoStatus = "Filled in, but not checked: Positive Physics isn't in front. Press Check Answers yourself."
            return
        }
        autoTrace.append("Check Answers at \(point)")
        await Mouse.click(at: point)
        autoSubmittedID = historyID
        try? await Task.sleep(for: .seconds(2.5))
        guard var look = await autoLook(watched), autoStillOn(runID, historyID) else { return }
        var accuracy = look.texts.map(\.text).first { $0.lowercased().contains("accuracy") }
        if accuracy == nil {   // small text up top: read the top right again, zoomed in
            try? await Task.sleep(for: .seconds(1))
            guard let again = await autoLook(watched), autoStillOn(runID, historyID) else { return }
            look = again
            let zoomed = await ScreenReader.texts(in: look.frame.full, region: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25))
            accuracy = (look.texts + zoomed).map(\.text).first { $0.lowercased().contains("accura") }
        }
        current?.anchorLines = look.lines
        current?.anchorThumbnail = look.frame.thumbnail
        autoTraceImage = look.frame.overview
        autoStatus = "Filled in and checked." + (accuracy.map { " \($0)." } ?? " Look over which ones are marked right.")
        // Not all right: solve again with the marks on screen and fix the wrong ones.
        if let accuracy, let percent = AutoRules.percent(after: "accuracy", in: accuracy), percent < 100 {
            if await retryAfterWrong("Check Answers showed \(percent)% accuracy; the wrong boxes are marked") { return }
            autoStatus = "Filled in and checked. \(accuracy). Tried again already, so the rest is left to you."
        }
    }

    /// Positive Physics: the typer Tabs onto each dropdown, and this opens it from the
    /// keyboard, reads its real choices off the screen and clicks the answer. If the
    /// answer isn't one of them, Claude picks from the real choices (text only, quick).
    private func dropdownPicker(_ solution: Solution, target: WindowInfo) -> (Int, Analysis.AnswerBox) async -> AnswerTyper.DropdownPick {
        { [weak self] index, box in
            guard let self else { return .failed("Stopped.") }
            return await self.pickFocusedDropdown(index, box, solution: solution, target: target)
        }
    }

    private func pickFocusedDropdown(_ index: Int, _ box: Analysis.AnswerBox, solution: Solution,
                                     target: WindowInfo) async -> AnswerTyper.DropdownPick {
        let keyboard = Keyboard()
        let name = "Box \(index + 1)"
        func close() async { await typer.pressEscapeInPage() }
        guard var menu = await openFocusedMenu(pid: target.pid, keyboard: keyboard) else {
            return .failed("\(name) should be a dropdown, but no menu opened (Tab may have landed somewhere else). Fill in the rest yourself.")
        }
        var wanted = box.answerLatex
        var pick = AutoRules.option(matching: wanted, in: menu.texts) ?? AutoRules.closestOption(to: wanted, in: menu.texts)
        if pick == nil && wanted.count > 1 {
            // Not one of the real choices: ask Claude which one it is.
            let choices = menu.texts.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            await close()
            guard !choices.isEmpty else { return .failed("Couldn't read \(name.lowercased())'s choices. Pick \(box.answerLatex) yourself.") }
            autoTrace.append("\(name) choices: \(choices)")
            let status = autoStatus
            autoStatus = "\(name): \(box.answerLatex) isn't a choice. Asking Claude which one fits…"
            let answer = await SolveEngine.pickChoice(question: solution.analysis.questionText, box: box, choices: choices,
                                                      options: preferences.secondOptions)
            guard let picked = answer.choice else {
                autoTrace.append("\(name): no pick (\(answer.problem ?? "?"))")
                return .failed("\(name)'s choices are: \(choices.joined(separator: " · ")). None fit \(box.answerLatex) (\(answer.problem ?? "no answer")), so pick one yourself.")
            }
            autoStatus = status
            autoTrace.append("\(name): Claude picked \(picked)")
            wanted = picked
            guard Windows.check(target) == .ready, let reopened = await openFocusedMenu(pid: target.pid, keyboard: keyboard) else {
                return .failed("Couldn't open \(name.lowercased())'s menu again. Pick \(picked) yourself.")
            }
            menu = reopened
            pick = AutoRules.option(matching: wanted, in: menu.texts) ?? AutoRules.closestOption(to: wanted, in: menu.texts)
        }
        if let pick {
            // The menu was opened from the keyboard, so it's picked from the keyboard too (a click
            // there doesn't take): type the start of the choice (the menu jumps to it), then Return.
            let text = menu.texts.first(where: { $0.box == pick })?.text ?? wanted
            let others = menu.texts.map(\.text).filter { $0 != text }
            var prefix = ""
            for character in text {
                prefix.append(character)
                if !others.contains(where: { $0.lowercased().hasPrefix(prefix.lowercased()) }) { break }
            }
            autoTrace.append("\(name): \(wanted) (typed \(prefix))")
            for character in prefix {
                keyboard.send(.text(String(character)))
                try? await Task.sleep(for: .milliseconds(40))
            }
            try? await Task.sleep(for: .milliseconds(200))
            keyboard.pressKey(CGKeyCode(kVK_Return))
        } else if wanted.count <= 3 {
            // A letter the menu's picture didn't show clearly: typing it jumps to it, Return picks it.
            autoTrace.append("\(name): \(wanted) (typed, not read)")
            for character in wanted {
                keyboard.send(.text(String(character)))
                try? await Task.sleep(for: .milliseconds(40))
            }
            try? await Task.sleep(for: .milliseconds(250))
            keyboard.pressKey(CGKeyCode(kVK_Return))
        } else {
            await close()
            return .failed("Couldn't find \(wanted) in \(name.lowercased())'s menu. Pick it yourself.")
        }
        // The menu fades out: give it a moment to go.
        for _ in 0..<12 where popupMenuFrame(pid: target.pid) != nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if popupMenuFrame(pid: target.pid) != nil {
            await close()
            return .failed("\(name)'s menu didn't close after picking \(wanted). Check it yourself.")
        }
        return .picked(wanted)
    }

    /// Opens the dropdown that has the keyboard focus (↓ does that on a Mac) and reads its menu.
    private func openFocusedMenu(pid: pid_t, keyboard: Keyboard) async -> (area: CGRect, texts: [ScreenText])? {
        if popupMenuFrame(pid: pid) == nil {
            keyboard.pressKey(CGKeyCode(kVK_DownArrow))
        }
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let frame = popupMenuFrame(pid: pid) else { continue }
            try? await Task.sleep(for: .milliseconds(150))   // let it finish drawing
            guard #available(macOS 15.2, *), let image = try? await SCScreenshotManager.captureImage(in: frame) else { return nil }
            // The chosen item has a check mark, often read as a letter in front ("V Sinks"): leave it out.
            let texts = await ScreenReader.texts(in: image, region: CGRect(x: 0, y: 0, width: 1, height: 1), zoom: 2).map { item in
                var item = item
                if let match = item.text.wholeMatch(of: /[vV✓✔√\/]\s+(.+)/) { item.text = String(match.output.1) }
                return item
            }
            return (frame, texts)
        }
        return nil
    }

    /// Where the browser's open dropdown menu is on screen (a pop-up menu window of its own), or nil.
    private func popupMenuFrame(pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  (info[kCGWindowLayer as String] as? Int) == menuLevel,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 20, rect.height > 10 else { continue }
            return rect
        }
        return nil
    }

    /// A fresh screenshot of the DeltaMath window: its text (with where each line
    /// is), and where the picture is on screen (nil if that's unclear: no clicking then).
    private func autoLook(_ window: CaptureWindow) async
        -> (frame: Frame, texts: [ScreenText], lines: [String], drawn: CGRect, window: CGRect?)? {
        do {
            let frame = try await WindowCapture.capture(window.windowID, sizes: preferences.captureSizes)
            let texts = await ScreenReader.texts(in: frame.full)   // Submit is looked for in all of it
            let drawn = ImageTools.drawnBounds(of: frame.full)
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            let screens = NSScreen.screens.map {   // top-left coordinates, like the window's frame
                CGRect(x: $0.frame.minX, y: mainHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
            }
            let onScreen = AutoRules.windowOnScreen(frame: frame.window.frame, screens: screens, drawn: drawn,
                                                    picture: CGSize(width: frame.full.width, height: frame.full.height))
            return (frame, texts, ScreenReader.lines(from: QuestionTracker.withoutBrowserBars(texts)), drawn, onScreen)
        } catch let error as CaptureError {
            autoStatus = "Stopped: \(error.message)"
        } catch {
            autoStatus = "Stopped: \(error.localizedDescription)"
        }
        return nil
    }

    private func showsSolvedQuestion(_ lines: [String]) -> Bool {
        guard let anchor = current?.anchorLines else { return false }
        return QuestionTracker.sameQuestion(anchor: QuestionTracker.significantLines(anchor),
                                            now: QuestionTracker.significantLines(lines))
    }

    /// True if more than a sliver of the window looks different from when it was solved (scrolled, resized).
    private func pageMoved(since anchor: Thumbnail?, now: Thumbnail?, limit: Double = 0.03) -> Bool {
        guard let anchor, let now, anchor.width == now.width, anchor.height == now.height else { return true }
        let changed = ChangeDetector.changedPixels(anchor, now, tolerance: preferences.pixelTolerance)
        return Double(changed) > limit * Double(now.width * now.height)
    }

    /// Types every box with read-back on; true only if every box reads back right.
    private func autoType(_ boxes: [Analysis.AnswerBox], into target: WindowInfo, startAt: Int,
                          picker: ((Int, Analysis.AnswerBox) async -> AnswerTyper.DropdownPick)? = nil,
                          leaveAsIs: Set<Int> = []) async -> Bool {
        typer.reset()
        typer.pickDropdown = picker
        typer.leaveAsIs = leaveAsIs
        var settings = preferences.entrySettings
        settings.readBack = true
        settings.autoAdvance = true
        settings.replaceExisting = true   // whatever is in a box is cleared first
        settings.submitsAfter = true
        autoTyping = true
        defer { autoTyping = false }
        return await withCheckedContinuation { continuation in
            typer.enter(boxes, into: target, settings: settings, bringToFront: false, startAt: startAt) { typer in
                guard case .finished = typer.state else { continuation.resume(returning: false); return }
                continuation.resume(returning: typer.entries.count == boxes.count - startAt
                                    && typer.entries.allSatisfy { $0.matched == true })
            }
        }
    }
}
