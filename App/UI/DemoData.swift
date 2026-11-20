//
//  DemoData.swift
//  Sample questions for `--snapshot` pictures of the app (and for checking
//  the layout), so the window can be shown without a real DeltaMath window,
//  permissions or a Claude call. Never used while you're watching a window.
//

import AppKit

enum DemoData {

    static func show(_ name: String, in assistant: Assistant) {
        assistant.hasScreenRecording = true
        assistant.hasAccessibility = true
        assistant.watched = CaptureWindow(windowID: 1, pid: 1, appName: "Google Chrome", bundleID: "com.google.Chrome",
                                          title: "DeltaMath - Google Chrome - Xay", frame: .zero)
        assistant.lastCapture = Date().addingTimeInterval(-1)
        assistant.preview = previewImage()
        switch name {
        case "empty":
            assistant.watched = nil
            assistant.preview = nil
            assistant.activity = .noWindow
        case "analyzing":
            assistant.activity = .analyzing("Solving it twice, separately…")
            assistant.analysisStarted = Date().addingTimeInterval(-12)
        case "choice":
            assistant.current = .init(solution: choiceSolution, anchorLines: [])
            assistant.activity = .watching
        default:
            assistant.current = .init(solution: systemSolution, anchorLines: [])
            assistant.activity = .watching
        }
    }

    static var systemSolution: Solution {
        let analysis = Analysis(
            readable: true, unreadableReason: "", isMathQuestion: true, topic: .systemsOfEquations,
            subtopic: "Solving by elimination", course: "Algebra 1",
            questionText: "Solve the system of equations.\n2x + 3y = 12\nx − y = 1",
            questionLatex: "2x+3y=12,\\ x-y=1", instructions: "Enter each answer as an integer or a fraction in simplest form.",
            answerKind: .typed,
            boxes: [.init(label: "x =", suffix: "", answerLatex: "3", answerPlain: "3"),
                    .init(label: "y =", suffix: "", answerLatex: "2", answerPlain: "2")],
            choices: [], graphInstructions: "", method: "Elimination",
            steps: [
                .init(title: "Make the y terms cancel", math: "3(x − y) = 3(1)  →  3x − 3y = 3",
                      explanation: "Multiply the second equation by 3 so the y terms are opposites."),
                .init(title: "Add the equations", math: "2x + 3y + 3x − 3y = 12 + 3  →  5x = 15",
                      explanation: "Adding removes y and leaves one equation in x."),
                .init(title: "Solve for x", math: "x = 15 ÷ 5 = 3", explanation: "Divide both sides by 5."),
                .init(title: "Substitute to find y", math: "3 − y = 1  →  y = 2",
                      explanation: "Put x = 3 into the second equation."),
            ],
            finalAnswer: "x = 3, y = 2", answerFormat: "Type 3 in the x box and 2 in the y box.",
            checks: [
                Check(kind: .substitute, description: "First equation with x = 3, y = 2", left: "2x + 3y = 12", right: "",
                      values: [.init(name: "x", value: "3"), .init(name: "y", value: "2")], places: 0, angle: .radians),
                Check(kind: .substitute, description: "Second equation with x = 3, y = 2", left: "x - y = 1", right: "",
                      values: [.init(name: "x", value: "3"), .init(name: "y", value: "2")], places: 0, angle: .radians),
            ],
            ambiguities: "", selfConfidence: .high)
        let cross = CrossCheck(readable: true, boxes: analysis.boxes, correctChoiceLabels: [], finalAnswer: "x = 3, y = 2")
        let verification = Verifier.verify(analysis, crossCheck: cross, crossCheckRan: true)
        let (confidence, reasons) = Verifier.confidence(analysis, verification)
        return Solution(analysis: analysis, verification: verification, confidence: confidence, reasons: reasons,
                        model: "sonnet", seconds: 24)
    }

    static var choiceSolution: Solution {
        let analysis = Analysis(
            readable: true, unreadableReason: "", isMathQuestion: true, topic: .exponentsAndRadicals,
            subtopic: "Simplifying radicals", course: "Algebra 1",
            questionText: "Which expression is equivalent to √72?", questionLatex: "\\sqrt{72}", instructions: "",
            answerKind: .multipleChoice, boxes: [],
            choices: [.init(label: "A", text: "6√2", correct: true), .init(label: "B", text: "2√6", correct: false),
                      .init(label: "C", text: "3√8", correct: false), .init(label: "D", text: "36√2", correct: false)],
            graphInstructions: "", method: "Perfect-square factors",
            steps: [.init(title: "Find the biggest perfect square", math: "72 = 36 · 2", explanation: "36 is a perfect square."),
                    .init(title: "Take its root", math: "√72 = √36 · √2 = 6√2", explanation: "√36 = 6.")],
            finalAnswer: "A: 6√2", answerFormat: "Click choice A.",
            checks: [Check(kind: .value, description: "√72 equals 6√2", left: "sqrt(72)", right: "6sqrt(2)",
                           values: [], places: 0, angle: .radians)],
            ambiguities: "", selfConfidence: .high)
        let cross = CrossCheck(readable: true, boxes: [], correctChoiceLabels: ["A"], finalAnswer: "A")
        let verification = Verifier.verify(analysis, crossCheck: cross, crossCheckRan: true)
        let (confidence, reasons) = Verifier.confidence(analysis, verification)
        return Solution(analysis: analysis, verification: verification, confidence: confidence, reasons: reasons,
                        model: "sonnet", seconds: 19)
    }

    /// A gray stand-in for the browser screenshot.
    private static func previewImage() -> NSImage {
        let size = NSSize(width: 640, height: 400)
        return NSImage(size: size, flipped: false) { rect in
            NSColor(hex: 0xF4F5F7).setFill()
            rect.fill()
            NSColor(hex: 0xDADDE2).setFill()
            NSRect(x: 0, y: rect.height - 36, width: rect.width, height: 36).fill()
            let text = "Solve the system of equations.\n\n2x + 3y = 12\nx − y = 1\n\nx = [        ]     y = [        ]"
            text.draw(at: NSPoint(x: 40, y: 170), withAttributes: [
                .font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor(hex: 0x1D1D1F),
            ])
            return true
        }
    }
}
