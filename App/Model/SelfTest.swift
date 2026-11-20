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

import AppKit

enum SelfTest {

    static func run(_ assistant: Assistant, report path: String) async {
        var report: [String: Any] = ["started": Date().description]
        defer {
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
        guard let window = assistant.availableWindows.first(where: { $0.title.contains("DeltaMath Assistant Practice") }) else {
            report["error"] = "Open TestPage/practice.html in a browser first (no window titled \"DeltaMath Assistant Practice\")."
            return
        }
        report["window"] = window.label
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
}
