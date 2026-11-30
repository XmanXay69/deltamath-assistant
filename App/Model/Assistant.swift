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
    /// What Auto mode is doing or why it left a question to you (nil when there's nothing to say).
    var autoStatus: String?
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
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var autoRunID = 0
    @ObservationIgnored private var autoTyping = false
    /// True while Auto mode clicks and types: the screen changes then are its own doing.
    @ObservationIgnored private var autoActing = false
    @ObservationIgnored private var autoSubmittedID: PersistentIdentifier?
    /// What the last Auto run decided, step by step (for the self-test report).
    @ObservationIgnored private(set) var autoTrace: [String] = []
    /// The screenshot the last Auto run clicked on (for the self-test report).
    @ObservationIgnored private(set) var autoTraceImage: CGImage?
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
        UserDefaults.standard.set([window.appName, window.title], forKey: "lastWindow")
    }

    func stopWatching() {
        cancelAuto()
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
            ?? availableWindows.first(where: { $0.pid == old.pid && $0.looksLikeDeltaMath }) {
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
            autoStatus = feedback == .accepted ? "Submitted. DeltaMath accepted it."
                                               : "Submitted. DeltaMath marked it wrong, so this one is left to you."
        }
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
                      sizes: preferences.captureSizes)
    }

    private func startAnalysis(_ frame: Frame, lines: [String], force: Bool = false) {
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
            startAutoIfReady()   // a second look at the same question stopped Auto mode; carry on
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
        autoStatus = nil
        startAutoIfReady()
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
            notice = "Choose the DeltaMath window first."
            return
        }
        guard let target = WindowMatch.axWindow(for: watched) else {
            guard !lookedAgain else {
                notice = "Can't find the DeltaMath window to type into. Is it minimized?"
                return
            }
            // Most likely full screen on another Space: switch to it, then look again once.
            NSRunningApplication(processIdentifier: watched.pid)?.activate()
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
        typer.enter(solution.analysis.boxes, into: target, settings: settings,
                    bringToFront: NSApp.isActive) { [weak self] typer in
            guard let self, case .finished = typer.state else { return }
            self.markEntered(historyID)
            guard let historyID else { return }
            if submit && typer.entries.allSatisfy({ $0.matched == true }) {
                self.cancelAuto()
                self.autoRunID += 1
                let runID = self.autoRunID
                self.autoTask = Task { [weak self] in
                    await self?.autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
                    if self?.autoRunID == runID { self?.autoTask = nil }
                }
            } else {
                Task { [weak self] in await self?.refreshAnchor(watched, historyID) }
            }
        }
    }

    /// After typing: the screen with the answers in it becomes the question's
    /// reference, so the typed answers don't look like a new question.
    private func refreshAnchor(_ watched: CaptureWindow, _ historyID: PersistentIdentifier) async {
        guard let look = await autoLook(watched), current?.historyID == historyID else { return }
        current?.anchorLines = look.lines
        current?.anchorThumbnail = look.frame.thumbnail
    }

    private func markEntered(_ historyID: PersistentIdentifier?) {
        guard current?.historyID == historyID else { return }
        current?.entered = true
        if let historyID, let item = modelContext?.model(for: historyID) as? HistoryItem {
            item.entered = true
            try? modelContext?.save()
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

    private func autoRun(_ solution: Solution, historyID: PersistentIdentifier, runID: Int) async {
        func stillOn() -> Bool {
            !Task.isCancelled && autoRunID == runID && preferences.autoMode && !isPaused && current?.historyID == historyID
        }

        // 1. DeltaMath in front, and you're not typing or clicking.
        var found: WindowInfo?
        while stillOn() {
            if let watched, let window = WindowMatch.axWindow(for: watched) {
                if Windows.check(window) != .ready {
                    autoStatus = "Waiting for the DeltaMath window to be in front."
                } else if Mouse.secondsSinceInput < 1.5 {
                    autoStatus = "Waiting for you to stop typing and clicking."
                } else {
                    found = window
                    break
                }
            } else if captureProblem != nil {
                autoStatus = "Can't see the DeltaMath window: \(captureProblem ?? "")"
            } else {
                // It's there (the screenshots work) but not in view: another Space or full screen.
                autoStatus = "Waiting for the DeltaMath window to be in front."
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
        let moved = pageMoved(since: current?.anchorThumbnail, now: look.frame.thumbnail)
        autoTraceImage = look.frame.overview
        autoTrace = ["box (both solves): \(point.map { "\($0.x), \($0.y)" } ?? "they don't agree or didn't say")",
                     "page moved since solving: \(moved)",
                     "window frame \(look.frame.window.frame), on screen \(look.window.map { "\($0)" } ?? "unclear"), drawn part \(look.drawn)"]
        if let point, !moved, let window = look.window, let onScreen = AutoRules.screenPoint(point, drawn: look.drawn, window: window) {
            guard Windows.check(target) == .ready else { autoStatus = "Stopped: DeltaMath isn't in front."; return }
            autoTrace.append("clicked at \(onScreen)")
            await Mouse.click(at: onScreen)
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard stillOn() else { return }

        // 4. Type and read back.
        autoStatus = "Typing the answer…"
        let typed = await autoType(solution.analysis.boxes, into: target)
        guard stillOn() else { return }
        guard typed else {
            autoStatus = "Stopped before submitting (see above). Nothing was submitted."
            return
        }
        markEntered(historyID)

        // 5. Submit.
        await autoSubmit(target: target, watched: watched, historyID: historyID, runID: runID)
    }

    private func autoStillOn(_ runID: Int, _ historyID: PersistentIdentifier) -> Bool {
        !Task.isCancelled && autoRunID == runID && preferences.autoMode && !isPaused && current?.historyID == historyID
    }

    /// Clicks Submit Answer (twice: once more to make sure) after every box was typed
    /// and read back right, then reads Correct / Incorrect off the page.
    private func autoSubmit(target: WindowInfo, watched: CaptureWindow, historyID: PersistentIdentifier, runID: Int) async {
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
        autoTrace.append("Submit at \(buttonOnScreen)")
        await Mouse.click(at: buttonOnScreen)

        // DeltaMath asks to make sure ("Verify Solution: Are you sure…?" with No / Yes):
        // watch for that box for a few seconds and press Yes. If no such box shows up
        // and the answer isn't marked yet, press Submit (or a Confirm button) once more.
        var secondDone = false
        for attempt in 0..<5 {
            try? await Task.sleep(for: .milliseconds(700))
            guard autoStillOn(runID, historyID), let again = await autoLook(watched) else { return }
            if QuestionTracker.feedback(in: QuestionTracker.addedLines(anchor: after.lines, now: again.lines)) != nil { break }
            let button = AutoRules.yesButton(in: again.texts) ?? (attempt == 4 ? AutoRules.secondSubmitButton(in: again.texts) : nil)
            if let button, let window = again.window,
               let point = AutoRules.screenPoint(CGPoint(x: button.midX, y: button.midY), drawn: again.drawn, window: window),
               Windows.check(target) == .ready {
                autoTrace.append("second click at \(point)")
                await Mouse.click(at: point)
                secondDone = true
                break
            }
        }
        if !secondDone { autoTrace.append("no second click needed") }

        autoSubmittedID = historyID
        autoStatus = "Clicked Submit Answer…"

        // Did the page react? Read it for a few seconds, looking for Correct / Incorrect
        // (a small "Correct!" on a big screen is too few pixels to count as a change).
        var reacted = false
        for _ in 0..<6 {
            try? await Task.sleep(for: .seconds(1))
            guard autoStillOn(runID, historyID), let look = await autoLook(watched), var question = current else { return }
            if !QuestionTracker.addedLines(anchor: after.lines, now: look.lines).isEmpty { reacted = true }
            noticeFeedback(look.lines, in: &question)   // sets the status when it finds one
            current = question
            if question.feedback != nil { return }
        }
        autoStatus = reacted ? "Submitted. Watching for Correct or Incorrect."
                             : "Clicked Submit Answer, but the page didn't change. Check it and press Submit yourself."
        if !reacted { autoSubmittedID = nil }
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
    private func pageMoved(since anchor: Thumbnail?, now: Thumbnail?) -> Bool {
        guard let anchor, let now, anchor.width == now.width, anchor.height == now.height else { return true }
        let changed = ChangeDetector.changedPixels(anchor, now, tolerance: preferences.pixelTolerance)
        return Double(changed) > 0.03 * Double(now.width * now.height)
    }

    /// Types every box with read-back on; true only if every box reads back right.
    private func autoType(_ boxes: [Analysis.AnswerBox], into target: WindowInfo) async -> Bool {
        typer.reset()
        var settings = preferences.entrySettings
        settings.readBack = true
        settings.autoAdvance = true
        settings.submitsAfter = true
        autoTyping = true
        defer { autoTyping = false }
        return await withCheckedContinuation { continuation in
            typer.enter(boxes, into: target, settings: settings, bringToFront: false) { typer in
                guard case .finished = typer.state else { continuation.resume(returning: false); return }
                continuation.resume(returning: typer.entries.count == boxes.count && typer.entries.allSatisfy { $0.matched == true })
            }
        }
    }
}
