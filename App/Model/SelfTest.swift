//
//  SelfTest.swift
//  A real-world test of the whole app on the practice page (TestPage/practice.html),
//  open in a browser window titled "DeltaMath Assistant Practice":
//
//    1. watches that window like you would (screenshots, change detection),
//    2. waits for the question to be solved and checked,
//    3. types the answers into the page's math boxes (the page puts the
//       cursor in the first box by itself; it's this app's own test page),
//    4. reads every box back,
//    5. if the page then checks the answer itself (practice.html?autocheck),
//       waits to see whether the app noticed "Correct!", and writes a report.
//
//  It never clicks Check Answer or Next. Hands off the keyboard and mouse while it runs.
//  Usage: --selftest=practice --report=/path.json [--quit]
//
//  --selftest=auto does the same with Auto mode instead of Enter Answer: the app
//  clicks into the first box, types, reads back and clicks the page's Check Answer
//  button itself; the report says whether "Correct!" was noticed. Auto mode is on
//  only for this run (the saved setting isn't changed).
//

import AppKit

enum SelfTest {

    /// `physics`: the Positive Physics tab, on TestPage/physics.html (always in Auto mode).
    static func run(_ assistant: Assistant, report path: String, auto: Bool = false, physics: Bool = false) async {
        let auto = auto || physics
        var report: [String: Any] = ["started": Date().description, "mode": physics ? "physics" : auto ? "auto" : "enter answer"]
        // Watching the practice page makes it the "last window"; put back the one you use, and your tab.
        let site: Site = physics ? .positivePhysics : .deltaMath
        let savedSite = assistant.preferences.site
        let lastWindow = UserDefaults.standard.stringArray(forKey: site.lastWindowKey)
        assistant.preferences.site = site
        defer {
            assistant.preferences.site = savedSite
            if let lastWindow { UserDefaults.standard.set(lastWindow, forKey: site.lastWindowKey) }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
        report["screenRecording"] = assistant.hasScreenRecording
        report["accessibility"] = assistant.hasAccessibility
        guard assistant.hasScreenRecording, assistant.hasAccessibility else {
            report["error"] = "Both permissions are needed for the self-test."
            return
        }

        // 1. Find and watch the practice page.
        await assistant.refreshWindows()
        // The practice window in front if there are several.
        let pageTitle = physics ? "Physics Practice" : "DeltaMath Assistant Practice"
        let practice = assistant.availableWindows.filter { $0.title.contains(pageTitle) }
        let inFront = practice.first { candidate in
            WindowMatch.axWindow(for: candidate).map { Windows.check($0) == .ready } ?? false
        }
        guard let window = inFront ?? practice.first else {
            report["error"] = "Open the practice page in a browser first (no window titled \"\(pageTitle)\")."
            return
        }
        report["window"] = window.label
        // Auto mode on for an Auto run, off otherwise (left on, it would start its own run on the
        // same question and stop this test's typing). For this run only: the saved setting stays.
        let savedAutoMode = assistant.preferences.autoMode
        assistant.setAutoMode(auto)
        UserDefaults.standard.set(savedAutoMode, forKey: "autoMode")
        assistant.choose(window)

        // 2. Wait for the solution (accuracy first, so this can take a minute),
        // keeping a timeline of what the app was doing.
        let started = Date()
        var timeline: [String] = []
        var lastActivity = ""
        defer { report["timeline"] = timeline }
        while assistant.current?.solution == nil {
            let now = String(describing: assistant.activity)
            if now != lastActivity {
                timeline.append("\(Int(Date().timeIntervalSince(started)))s \(now)")
                lastActivity = now
            }
            if case .problem(let message) = assistant.activity {
                report["error"] = message
                return
            }
            if Date().timeIntervalSince(started) > 300 {
                report["error"] = "No solution after 5 minutes (activity: \(assistant.activity))"
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let solution = assistant.current?.solution else { return }
        report["solveSeconds"] = Int(Date().timeIntervalSince(started))
        report["question"] = solution.analysis.questionText
        report["topic"] = solution.analysis.topic.rawValue
        report["answers"] = solution.analysis.boxes.map { ["label": $0.label, "latex": $0.answerLatex] }
        report["confidence"] = solution.confidence.rawValue
        report["reasons"] = solution.reasons
        guard !solution.analysis.boxes.isEmpty else {
            report["note"] = "Nothing to type for this question (\(solution.analysis.answerKind.rawValue))."
            return
        }

        // 3 and 4. Type and read back. The test page is this app's own, so no confirmation.
        if auto {
            // The test's own page: bring it to the front (Auto mode itself never does this).
            if let target = WindowMatch.axWindow(for: window) { Windows.bringToFront(target) }
            await runAuto(assistant, into: &report, path: path)
            return
        }
        assistant.enterAnswer(confirmed: true)
        let typingStarted = Date()
        try? await Task.sleep(for: .milliseconds(300))
        while assistant.typer.state.isWorking && Date().timeIntervalSince(typingStarted) < 120 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        report["typingSeconds"] = Int(Date().timeIntervalSince(typingStarted))
        report["typing"] = String(describing: assistant.typer.state)
        report["boxes"] = assistant.typer.entries.map {
            ["box": $0.index + 1, "answer": $0.answer, "shown": $0.shown, "style": $0.style.rawValue,
             "matched": $0.matched.map { $0 ? "yes" : "no" } ?? "not read"] as [String: Any]
        }
        if case .finished = assistant.typer.state {
            report["passed"] = assistant.typer.entries.allSatisfy { $0.matched == true }
        } else {
            report["passed"] = false
            return
        }

        // 5. If the page checks the answer (the practice page does with ?autocheck),
        // does the app notice "Correct!" / "Incorrect"? Wait up to 25 seconds.
        let waiting = Date()
        while assistant.current?.feedback == nil && Date().timeIntervalSince(waiting) < 25 {
            try? await Task.sleep(for: .milliseconds(500))
        }
        report["feedback"] = assistant.current?.feedback?.rawValue ?? "none noticed"
        report["feedbackSeconds"] = Int(Date().timeIntervalSince(waiting))
    }

    /// Auto mode does the typing and the clicking; this only watches and writes down what happened.
    private static func runAuto(_ assistant: Assistant, into report: inout [String: Any], path: String) async {
        let started = Date()
        var statuses: [String] = []
        func note() {
            let now = assistant.autoStatus ?? "-"
            if statuses.last?.hasSuffix(now) != true { statuses.append("\(Int(Date().timeIntervalSince(started)))s \(now)") }
        }
        // Until it submits, gives up, or 4 minutes pass (a retry after a wrong answer solves again).
        while Date().timeIntervalSince(started) < 240 {
            note()
            let status = assistant.autoStatus ?? ""
            if (status.hasPrefix("Submitted") && !status.contains("wrong")) || status.hasPrefix("Correct") || status.hasPrefix("Stopped")
                || (status.hasPrefix("Filled in") && (status.contains("100%") || status.contains("left to you")))
                || status.hasPrefix("Looked again")
                || status.hasPrefix("Typed and checked") || status.hasPrefix("Clicked Submit Answer, but")
                || status.contains("left to you") { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        report["boxes"] = assistant.typer.entries.map {
            ["box": $0.index + 1, "answer": $0.answer, "shown": $0.shown, "matched": $0.matched.map { $0 ? "yes" : "no" } ?? "not read"] as [String: Any]
        }
        report["typing"] = String(describing: assistant.typer.state)
        let submitted = ["Submitted", "Correct", "Filled in and checked"].contains { (assistant.autoStatus ?? "").hasPrefix($0) }
        report["submitted"] = submitted
        report["submitSeconds"] = Int(Date().timeIntervalSince(started))
        let checked = (assistant.autoStatus ?? "").hasPrefix("Filled in and checked")
        if submitted && !checked {
            let waiting = Date()
            while assistant.current?.feedback == nil && Date().timeIntervalSince(waiting) < 25 {
                try? await Task.sleep(for: .milliseconds(500))
            }
            note()
            report["feedback"] = assistant.current?.feedback?.rawValue ?? "none noticed"
            report["feedbackSeconds"] = Int(Date().timeIntervalSince(waiting))
        }
        report["autoStatuses"] = statuses
        report["autoTrace"] = assistant.autoTrace
        if let image = assistant.autoTraceImage {
            try? ImageTools.writePNG(image, to: URL(fileURLWithPath: path + ".png"))
        }
        report["passed"] = checked ? (assistant.autoStatus ?? "").contains("100%") : submitted && assistant.current?.feedback == .accepted
        assistant.setAutoMode(false)
    }
}
