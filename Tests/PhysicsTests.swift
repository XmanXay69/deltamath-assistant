import CoreGraphics
import Foundation
import Testing

/// The Positive Physics tab: picking menu choices and comparing two solves of a worksheet.
struct PhysicsTests {

    @Test func closestMenuChoice() {
        let menu = [ScreenText(text: "The particles are spread farther apart.", box: CGRect(x: 0, y: 0, width: 1, height: 0.3)),
                    ScreenText(text: "The particles are packed more tightly.", box: CGRect(x: 0, y: 0.3, width: 1, height: 0.3)),
                    ScreenText(text: "The particles are larger.", box: CGRect(x: 0, y: 0.6, width: 1, height: 0.3))]
        #expect(AutoRules.closestOption(to: "Particles are packed more tightly", in: menu)?.minY == 0.3)
        #expect(AutoRules.closestOption(to: "2. The particles are packed more tightly.", in: menu)?.minY == 0.3)
        #expect(AutoRules.closestOption(to: "Packed tightly", in: menu) == nil)        // not the same words
        #expect(AutoRules.closestOption(to: "particles", in: menu) == nil)             // in all of them
        let sinkFloat = [ScreenText(text: "Floats", box: .zero), ScreenText(text: "Sinks", box: CGRect(x: 0, y: 1, width: 1, height: 1))]
        #expect(AutoRules.closestOption(to: "It sinks", in: sinkFloat)?.minY == 1)
    }

    @Test func accuracyPercent() {
        #expect(AutoRules.percent(after: "accuracy", in: "Completion: 100% Accuracy: 28%") == 28)
        #expect(AutoRules.percent(after: "accuracy", in: "Accuracy: 100%") == 100)
        #expect(AutoRules.percent(after: "accuracy", in: "Completion: 50%") == nil)
    }

    @Test func worksheetNumbersAgreeWithinRounding() {
        func dropdown(_ text: String) -> Analysis.AnswerBox { var b = box(text); b.kind = "dropdown"; return b }
        let first = sampleAnalysis(boxes: [box("1.18", "1.18"), dropdown("Sinks"), dropdown("Particles are packed more tightly")])
        // A calculation instead of the rounded number, and other words for a hidden-choice dropdown.
        let cross = CrossCheck(readable: true, boxes: [box("31.2/26.4", "31.2/26.4"), dropdown("It sinks"), dropdown("Closer together")],
                               correctChoiceLabels: [], finalAnswer: "")
        let physics = Verifier.compare(first, cross, ran: true, looseDropdowns: true)
        #expect(physics.0 == .unclear)
        let math = Verifier.compare(first, cross, ran: true)
        #expect(math.0 == .disagrees)
        let wrong = CrossCheck(readable: true, boxes: [box("1.25", "1.25"), dropdown("Sinks"), dropdown("Particles are packed more tightly")],
                               correctChoiceLabels: [], finalAnswer: "")
        #expect(Verifier.compare(first, wrong, ran: true, looseDropdowns: true).0 == .disagrees)
    }
}

@Suite struct SolutionListTests {
    @Test func splitsOnlyTopLevelCommas() {
        #expect(MathKeys.listPieces("-1, \\frac{7}{4}") == ["-1", "\\frac{7}{4}"])
        #expect(MathKeys.listPieces("2,-3,5") == ["2", "-3", "5"])
        #expect(MathKeys.listPieces("(2, 3)") == ["(2, 3)"])
        #expect(MathKeys.listPieces("(-\\infty, 4]") == ["(-\\infty, 4]"])
        #expect(MathKeys.listPieces("\\frac{1}{2}") == ["\\frac{1}{2}"])
        #expect(MathKeys.listPieces("3,") == ["3,"])
    }
}
