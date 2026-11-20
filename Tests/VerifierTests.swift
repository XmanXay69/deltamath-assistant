import Foundation
import Testing

func check(_ kind: Check.Kind, _ left: String, _ right: String = "", values: [(String, String)] = [],
           places: Int = 0, angle: AngleUnit = .radians) -> Check {
    Check(kind: kind, description: "test", left: left, right: right,
          values: values.map { Check.Value(name: $0.0, value: $0.1) }, places: places, angle: angle)
}

func box(_ latex: String, _ plain: String = "", label: String = "") -> Analysis.AnswerBox {
    Analysis.AnswerBox(label: label, suffix: "", answerLatex: latex, answerPlain: plain)
}

/// A solution the way Claude would send it, for tests.
func sampleAnalysis(boxes: [Analysis.AnswerBox] = [box("5", "5", label: "x =")], checks: [Check] = [],
                    kind: AnswerKind = .typed, choices: [Analysis.Choice] = [],
                    instructions: String = "", ambiguities: String = "",
                    confidence: Analysis.SelfConfidence = .high) -> Analysis {
    Analysis(readable: true, unreadableReason: "", isMathQuestion: true, topic: .linearEquations,
             subtopic: "Two-step equations", course: "Algebra 1", questionText: "Solve for x: 3x + 5 = 20",
             questionLatex: "3x+5=20", instructions: instructions, answerKind: kind, boxes: boxes, choices: choices,
             graphInstructions: "", method: "Inverse operations", steps: [], finalAnswer: "x = 5",
             answerFormat: "Type 5", checks: checks, ambiguities: ambiguities, selfConfidence: confidence)
}

struct VerifierTests {
    @Test func substituteChecks() {
        #expect(Verifier.run(check(.substitute, "3x + 5 = 20", values: [("x", "5")])).outcome == .passed)
        #expect(Verifier.run(check(.substitute, "3x + 5 = 20", values: [("x", "4")])).outcome == .failed)
        #expect(Verifier.run(check(.substitute, "x^2 - 2 = 0", values: [("x", "sqrt(2)")])).outcome == .passed)
        #expect(Verifier.run(check(.substitute, "2x - 1 < 7", values: [("x", "3")])).outcome == .passed)
        #expect(Verifier.run(check(.substitute, "2x + 3y = 12", values: [("x", "3"), ("y", "2")])).outcome == .passed)
        // A statement with no "=" can't be checked by substitution.
        #expect(Verifier.run(check(.substitute, "3x + 5", values: [("x", "5")])).outcome == .couldNotEvaluate)
        // Missing values can't be checked either (and don't count as passing).
        #expect(Verifier.run(check(.substitute, "x + y = 3", values: [("x", "1")])).outcome == .couldNotEvaluate)
    }

    @Test func otherChecks() {
        #expect(Verifier.run(check(.equivalent, "x^2 - x - 6", "(x+2)(x-3)")).outcome == .passed)
        #expect(Verifier.run(check(.equivalent, "x^2 - x - 6", "(x-2)(x+3)")).outcome == .failed)
        #expect(Verifier.run(check(.value, "sqrt(50)", "5sqrt(2)")).outcome == .passed)
        #expect(Verifier.run(check(.value, "3/4", "0.75")).outcome == .passed)
        #expect(Verifier.run(check(.value, "3/4", "0.7")).outcome == .failed)
        #expect(Verifier.run(check(.rounding, "sqrt(2)", "1.41", places: 2)).outcome == .passed)
        #expect(Verifier.run(check(.rounding, "sqrt(2)", "1.42", places: 2)).outcome == .failed)
        #expect(Verifier.run(check(.rounding, "10tan(35)", "7.0", places: 1, angle: .degrees)).outcome == .passed)
        #expect(Verifier.run(check(.value, "3 +", "3")).outcome == .couldNotEvaluate)
    }

    @Test func comparingTheSecondSolve() {
        let analysis = sampleAnalysis(boxes: [box("\\frac{3}{4}", "3/4")])
        func cross(_ boxes: [Analysis.AnswerBox], readable: Bool = true) -> CrossCheck {
            CrossCheck(readable: readable, boxes: boxes, correctChoiceLabels: [], finalAnswer: "")
        }
        #expect(Verifier.compare(analysis, cross([box("0.75", "0.75")]), ran: true).0 == .agrees)
        #expect(Verifier.compare(analysis, cross([box("\\frac{6}{8}", "")]), ran: true).0 == .agrees)
        #expect(Verifier.compare(analysis, cross([box("\\frac{4}{3}", "4/3")]), ran: true).0 == .disagrees)
        #expect(Verifier.compare(analysis, cross([box("1"), box("2")]), ran: true).0 == .disagrees)
        #expect(Verifier.compare(analysis, cross([], readable: false), ran: true).0 == .unclear)
        #expect(Verifier.compare(analysis, nil, ran: false).0 == .notRun)

        // All solutions of an equation, in any order.
        let roots = sampleAnalysis(boxes: [box("2,-3", "2, -3")])
        #expect(Verifier.compare(roots, cross([box("-3, 2", "-3, 2")]), ran: true).0 == .agrees)
        // But a point is a point: (2, 3) isn't (3, 2).
        let point = sampleAnalysis(boxes: [box("(2,3)", "(2, 3)")])
        #expect(Verifier.compare(point, cross([box("(3,2)", "(3, 2)")]), ran: true).0 == .disagrees)
        // Inequalities written either way round.
        let inequality = sampleAnalysis(boxes: [box("x\\le5", "x <= 5")])
        #expect(Verifier.compare(inequality, cross([box("5\\ge x", "5 >= x")]), ran: true).0 == .agrees)
        // Factored forms in a different order.
        let factored = sampleAnalysis(boxes: [box("(x+2)(x-3)", "(x+2)(x-3)")])
        #expect(Verifier.compare(factored, cross([box("(x-3)(x+2)", "(x-3)(x+2)")]), ran: true).0 == .agrees)
    }

    @Test func multipleChoice() {
        let analysis = sampleAnalysis(boxes: [], kind: .multipleChoice, choices: [
            .init(label: "A", text: "2", correct: false), .init(label: "B", text: "5", correct: true),
        ])
        let same = CrossCheck(readable: true, boxes: [], correctChoiceLabels: ["B"], finalAnswer: "B")
        let other = CrossCheck(readable: true, boxes: [], correctChoiceLabels: ["A"], finalAnswer: "A")
        #expect(Verifier.compare(analysis, same, ran: true).0 == .agrees)
        #expect(Verifier.compare(analysis, other, ran: true).0 == .disagrees)
    }

    @Test func answerFormat() {
        let unreduced = sampleAnalysis(boxes: [box("\\frac{6}{8}", "6/8")])
        #expect(Verifier.formatNotes(unreduced) == ["The answer has 6/8, which simplifies to 3/4"])
        let tooPrecise = sampleAnalysis(boxes: [box("4.123", "4.123")], instructions: "Round to the nearest tenth.")
        #expect(Verifier.formatNotes(tooPrecise).count == 1)
        let fine = sampleAnalysis(boxes: [box("4.1", "4.1")], instructions: "Round to the nearest tenth.")
        #expect(Verifier.formatNotes(fine).isEmpty)
    }

    @Test func confidence() {
        let good = sampleAnalysis(checks: [check(.substitute, "3x+5=20", values: [("x", "5")])])
        let agree = CrossCheck(readable: true, boxes: [box("5", "5")], correctChoiceLabels: [], finalAnswer: "5")
        let disagree = CrossCheck(readable: true, boxes: [box("4", "4")], correctChoiceLabels: [], finalAnswer: "4")

        func level(_ analysis: Analysis, _ cross: CrossCheck?, ran: Bool = true) -> Confidence {
            Verifier.confidence(analysis, Verifier.verify(analysis, crossCheck: cross, crossCheckRan: ran)).0
        }
        #expect(level(good, agree) == .high)
        #expect(level(good, disagree) == .low)
        #expect(level(good, nil, ran: false) == .medium)                 // no second opinion
        #expect(level(sampleAnalysis(), agree) == .medium)               // no checks the app could work out
        let wrong = sampleAnalysis(checks: [check(.substitute, "3x+5=20", values: [("x", "4")])])
        #expect(level(wrong, agree) == .low)                             // a failed check always wins
        let unsure = sampleAnalysis(checks: good.checks, ambiguities: "The exponent might be 2 or z")
        #expect(level(unsure, agree) == .medium)
        var unreadable = good
        unreadable.readable = false
        #expect(level(unreadable, agree) == .low)
    }

    /// The JSON Claude sends decodes into an Analysis (snake_case keys).
    @Test func decodesClaudesAnswer() throws {
        let json = """
        {"readable": true, "unreadable_reason": "", "is_math_question": true, "topic": "Systems of equations",
         "subtopic": "Elimination", "course": "Algebra 1", "question_text": "Solve: x + y = 5, x − y = 1",
         "question_latex": "x+y=5,\\\\ x-y=1", "instructions": "", "answer_kind": "typed",
         "boxes": [{"label": "x =", "suffix": "", "answer_latex": "3", "answer_plain": "3"},
                   {"label": "y =", "suffix": "", "answer_latex": "2", "answer_plain": "2"}],
         "choices": [], "graph_instructions": "", "method": "Elimination",
         "steps": [{"title": "Add the equations", "math": "2x = 6", "explanation": "y cancels."}],
         "final_answer": "x = 3, y = 2", "answer_format": "Type 3 and 2.",
         "checks": [{"kind": "substitute", "description": "First equation", "left": "x + y = 5", "right": "",
                     "values": [{"name": "x", "value": "3"}, {"name": "y", "value": "2"}], "places": 0, "angle": "radians"}],
         "ambiguities": "", "self_confidence": "high"}
        """
        let analysis = try ClaudeCLI.decode(Analysis.self, from: Data(json.utf8))
        #expect(analysis.topic == .systemsOfEquations)
        #expect(analysis.boxes.map(\.label) == ["x =", "y ="])
        #expect(Verifier.run(analysis.checks[0]).outcome == .passed)
    }

    @Test func pullsTheAnswerOutOfClaudeCodesReply() throws {
        let reply = #"{"type":"result","is_error":false,"result":"","structured_output":{"readable":true,"boxes":[],"correct_choice_labels":["C"],"final_answer":"C"}}"#
        let data = try ClaudeCLI.structuredAnswer(stdout: Data(reply.utf8), stderr: Data(), status: 0)
        let cross = try ClaudeCLI.decode(CrossCheck.self, from: data)
        #expect(cross.correctChoiceLabels == ["C"])

        let error = #"{"type":"result","is_error":true,"result":"Not logged in · Please run /login"}"#
        #expect(throws: ClaudeCLI.Failure.notLoggedIn) {
            try ClaudeCLI.structuredAnswer(stdout: Data(error.utf8), stderr: Data(), status: 1)
        }
        // JSON in a text reply (inside ``` fences) still works.
        let fenced = #"{"is_error":false,"result":"```json\n{\"readable\":false,\"boxes\":[],\"correct_choice_labels\":[],\"final_answer\":\"\"}\n```"}"#
        let fromText = try ClaudeCLI.structuredAnswer(stdout: Data(fenced.utf8), stderr: Data(), status: 0)
        #expect(try ClaudeCLI.decode(CrossCheck.self, from: fromText).readable == false)
    }
}
