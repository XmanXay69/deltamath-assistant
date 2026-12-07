import CoreGraphics
import Foundation
import Testing

/// A box with the place Claude saw it (fractions of the screenshot).
private func placed(_ latex: String, _ x: Double?, _ y: Double?) -> Analysis.AnswerBox {
    var answer = box(latex, latex)
    answer.x = x
    answer.y = y
    return answer
}

/// A solution whose second solve put its boxes at `crossBoxes` (the same as `boxes` if not given).
private func solution(boxes: [Analysis.AnswerBox] = [placed("5", 0.40, 0.50)], kind: AnswerKind = .typed,
                      crossBoxes: [Analysis.AnswerBox]? = nil, confidence: Confidence = .high) -> Solution {
    let analysis = sampleAnalysis(boxes: boxes, checks: [check(.substitute, "3x+5=20", values: [("x", "5")])], kind: kind)
    let cross = CrossCheck(readable: true, boxes: crossBoxes ?? boxes, correctChoiceLabels: [], finalAnswer: "5")
    return Solution(analysis: analysis, verification: Verifier.verify(analysis, crossCheck: cross, crossCheckRan: true),
                    confidence: confidence, reasons: [], model: "test", seconds: 1)
}

struct AutoRulesTests {

    @Test func typedAnswersGoAtAnyConfidence() {
        #expect(AutoRules.decision(for: solution(), entered: false, feedback: nil) == .go)
        #expect(AutoRules.decision(for: solution(confidence: .medium), entered: false, feedback: nil) == .go)
        #expect(AutoRules.decision(for: solution(confidence: .low), entered: false, feedback: nil) == .go)

        func skipped(_ decision: AutoRules.Decision) -> Bool { if case .skip = decision { return true } else { return false } }
        #expect(skipped(AutoRules.decision(for: solution(), entered: true, feedback: nil)))          // typed already
        #expect(skipped(AutoRules.decision(for: solution(), entered: false, feedback: .accepted)))  // answered already
        #expect(skipped(AutoRules.decision(for: solution(), entered: false, feedback: .rejected)))  // a retry is a new solve
        #expect(skipped(AutoRules.decision(for: solution(kind: .graph), entered: false, feedback: nil)))
        #expect(skipped(AutoRules.decision(for: solution(boxes: [], kind: .multipleChoice), entered: false, feedback: nil)))
        // Multiple choice with the correct choice's place: clicked.
        let choices = [Analysis.Choice(label: "A", text: "x^2+9", correct: false, x: 0.3, y: 0.5),
                       Analysis.Choice(label: "B", text: "x^2+6x+9", correct: true, x: 0.3, y: 0.55)]
        let picked = sampleAnalysis(boxes: [], checks: [check(.substitute, "3x+5=20", values: [("x", "5")])], kind: .multipleChoice, choices: choices)
        let mc = Solution(analysis: picked, verification: Verifier.verify(picked, crossCheck: nil, crossCheckRan: false),
                          confidence: .medium, reasons: [], model: "test", seconds: 1)
        #expect(AutoRules.decision(for: mc, entered: false, feedback: nil) == .go)
    }

    @Test func submitLabels() {
        for label in ["Submit Answer", "SUBMIT ANSWER", "  Submit   Answer ", "Submit answer!", "Check Answer", "Submit"] {
            #expect(AutoRules.isSubmitLabel(label), "\(label)")
        }
        for label in ["Submit Assignment", "Next Problem", "Submit Answer to see more", "Check Work Later",
                      "Show Example", "Answer", ""] {
            #expect(!AutoRules.isSubmitLabel(label), "\(label)")
        }
        // One misread letter in a longer word (as read from a squeezed full-screen picture).
        #expect(AutoRules.isSubmitLabel("Submit Answe"))
        #expect(AutoRules.isSubmitLabel("Subrnit Answer") == false)   // two changes in one word
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Next Probler", box: .zero)]) == .zero)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Next Sectlon", box: .zero)]) == .zero)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Text Problem", box: .zero)]) == nil)   // short words exact
    }

    @Test func submitButtonMustBeOnScreenOnce() {
        let button = CGRect(x: 0.42, y: 0.71, width: 0.1, height: 0.03)
        let page = [ScreenText(text: "Solve for x: 3x + 5 = 20", box: CGRect(x: 0.1, y: 0.3, width: 0.4, height: 0.03)),
                    ScreenText(text: "Submit Answer", box: button),
                    ScreenText(text: "Next Problem", box: CGRect(x: 0.6, y: 0.71, width: 0.1, height: 0.03))]
        #expect(AutoRules.submitButton(in: page) == button)
        #expect(AutoRules.submitButton(in: Array(page.prefix(1))) == nil)                       // none
        let twice = page + [ScreenText(text: "Submit Answer", box: CGRect(x: 0.42, y: 0.9, width: 0.1, height: 0.03))]
        #expect(AutoRules.submitButton(in: twice) == nil)                                       // which one?
    }

    @Test func secondSubmitClick() {
        let submit = CGRect(x: 0.4, y: 0.7, width: 0.1, height: 0.03)
        let confirm = CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.03)
        // A Confirm button appeared: that one.
        #expect(AutoRules.secondSubmitButton(in: [ScreenText(text: "Submit Answer", box: submit),
                                                  ScreenText(text: "Confirm", box: confirm)]) == confirm)
        // Otherwise Submit Answer again.
        #expect(AutoRules.secondSubmitButton(in: [ScreenText(text: "Submit Answer", box: submit)]) == submit)
        #expect(AutoRules.secondSubmitButton(in: [ScreenText(text: "Next Problem", box: confirm)]) == nil)
    }

    /// A dropdown, then a box (like Growth/Decay, then the percent).
    @Test func dropdowns() {
        var menu = placed("Decay", 0.30, 0.62)
        menu.kind = "dropdown"
        let percent = placed("8.7", 0.37, 0.62)
        let mixed = solution(boxes: [menu, percent])
        #expect(AutoRules.firstTypedIndex(mixed) == 1)
        #expect(AutoRules.firstBoxPoint(mixed) == CGPoint(x: 0.37, y: 0.62))   // the box you type into, not the menu
        #expect(AutoRules.boxPoint(mixed, 0) == CGPoint(x: 0.30, y: 0.62))
        #expect(AutoRules.firstTypedIndex(solution(boxes: [menu])) == nil)       // only a dropdown

        // The open menu's choices: the answer's line, never a sentence that mentions it.
        let decay = CGRect(x: 0.4, y: 0.55, width: 0.1, height: 0.04)
        let open = [ScreenText(text: "✓ Growth", box: CGRect(x: 0.4, y: 0.5, width: 0.1, height: 0.04)),
                    ScreenText(text: "Decay", box: decay),
                    ScreenText(text: "identify whether the change represents growth or decay", box: .zero)]
        #expect(AutoRules.option(matching: "Decay", in: open) == decay)
        #expect(AutoRules.option(matching: "Increase", in: open) == nil)
        #expect(AutoRules.menuChoices(open) == ["✓ Growth", "Decay"])

        // Does the dropdown show it now? Only text right where the dropdown is counts.
        let shown = [ScreenText(text: "Decay", box: CGRect(x: 0.27, y: 0.605, width: 0.06, height: 0.03))]
        #expect(AutoRules.choiceShown("Decay", near: CGPoint(x: 0.30, y: 0.62), in: shown))
        #expect(!AutoRules.choiceShown("Decay", near: CGPoint(x: 0.70, y: 0.20), in: shown))
        #expect(!AutoRules.choiceShown("Growth", near: CGPoint(x: 0.30, y: 0.62), in: shown))
        // As read live from a full-screen window: one letter off, and the arrow read as "v".
        let live = [ScreenText(text: "Decav v", box: CGRect(x: 0.23, y: 0.34, width: 0.05, height: 0.03))]
        #expect(AutoRules.choiceShown("Decay", near: CGPoint(x: 0.252, y: 0.352), in: live))
        #expect(!AutoRules.choiceShown("Growth", near: CGPoint(x: 0.252, y: 0.352), in: live))
    }

    @Test func nextProblem() {
        let next = CGRect(x: 0.85, y: 0.12, width: 0.08, height: 0.03)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Correct!", box: .zero), ScreenText(text: "Next Problem", box: next)]) == next)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Next Problem Set", box: next)]) == nil)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Next Problem", box: next), ScreenText(text: "Next Problem", box: .zero)]) == nil)
        // The end of a section: Next Section.
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Correct!", box: .zero), ScreenText(text: "Next Section", box: next)]) == next)
        #expect(AutoRules.nextProblemButton(in: [ScreenText(text: "Next Problem", box: next), ScreenText(text: "Next Section", box: .zero)]) == next)
    }

    /// DeltaMath's "Verify Solution" box: Yes is pressed, never No, and only while it's asking.
    @Test func verifySolutionYes() {
        let yes = CGRect(x: 0.55, y: 0.6, width: 0.05, height: 0.03)
        let dialog = [ScreenText(text: "Verify Solution", box: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.03)),
                      ScreenText(text: "Are you sure you want to submit this answer?", box: CGRect(x: 0.4, y: 0.45, width: 0.3, height: 0.03)),
                      ScreenText(text: "No", box: CGRect(x: 0.42, y: 0.6, width: 0.05, height: 0.03)),
                      ScreenText(text: "Yes", box: yes)]
        #expect(AutoRules.yesButton(in: dialog) == yes)
        #expect(AutoRules.secondSubmitButton(in: dialog + [ScreenText(text: "Submit Answer", box: .zero)]) == yes)
        // A "Yes" with nothing asking isn't pressed.
        #expect(AutoRules.yesButton(in: [ScreenText(text: "Yes", box: yes)]) == nil)
        // "No  Yes" read as one line: the Yes word in it.
        let merged = ScreenText(text: "No Yes", box: CGRect(x: 0.42, y: 0.6, width: 0.18, height: 0.03),
                                words: [ScreenText(text: "No", box: CGRect(x: 0.42, y: 0.6, width: 0.04, height: 0.03)),
                                        ScreenText(text: "Yes", box: yes)])
        #expect(AutoRules.yesButton(in: Array(dialog.prefix(2)) + [merged]) == yes)
        // Where to look again, zoomed in: around and below the question; nothing when nobody asks.
        let area = AutoRules.confirmButtonsArea(in: dialog)
        #expect(area?.contains(CGPoint(x: yes.midX, y: yes.midY)) == true)
        #expect(AutoRules.confirmButtonsArea(in: [ScreenText(text: "Check Answer", box: yes)]) == nil)
    }

    @Test func firstBoxNeedsBothSolvesToAgree() {
        // Close together: the middle of the two.
        let close = solution(boxes: [placed("5", 0.40, 0.50)], crossBoxes: [placed("5", 0.42, 0.48)])
        let point = AutoRules.firstBoxPoint(close)
        #expect(point != nil)
        #expect(abs((point?.x ?? 0) - 0.41) < 1e-9 && abs((point?.y ?? 0) - 0.49) < 1e-9)
        // Far apart or missing in the second solve: where the first solve saw it.
        #expect(AutoRules.firstBoxPoint(solution(boxes: [placed("5", 0.40, 0.50)], crossBoxes: [placed("5", 0.60, 0.50)])) == CGPoint(x: 0.40, y: 0.50))
        #expect(AutoRules.firstBoxPoint(solution(boxes: [placed("5", 0.40, 0.50)], crossBoxes: [placed("5", nil, nil)])) == CGPoint(x: 0.40, y: 0.50))
        // Off the picture or missing in the first: no click.
        #expect(AutoRules.firstBoxPoint(solution(boxes: [placed("5", 1.40, 0.50)], crossBoxes: [placed("5", 1.40, 0.50)])) == nil)
        #expect(AutoRules.firstBoxPoint(solution(boxes: [placed("5", nil, nil)], crossBoxes: [placed("5", 0.40, 0.50)])) == nil)
    }

    @Test func normalWindowMapsOntoItsFrame() {
        let frame = CGRect(x: 100, y: 50, width: 1000, height: 800)
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let window = AutoRules.windowOnScreen(frame: frame, screens: [CGRect(x: 0, y: 0, width: 1920, height: 1080)],
                                              drawn: whole, picture: CGSize(width: 2000, height: 1600))
        #expect(window == frame)
        #expect(AutoRules.screenPoint(CGPoint(x: 0.5, y: 0.25), drawn: whole, window: frame) == CGPoint(x: 600, y: 250))
        #expect(AutoRules.screenPoint(CGPoint(x: 1.2, y: 0.25), drawn: whole, window: frame) == nil)
    }

    /// Measured on a full-screen Chrome window: macOS gives the page area as its frame,
    /// the screenshot holds the whole 1920x1080 window squeezed into 1704x958.
    @Test func fullScreenWindowMapsOntoItsScreen() {
        let frame = CGRect(x: 0, y: 122, width: 1920, height: 958)
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -1512, y: 98, width: 1512, height: 982)]
        let drawn = CGRect(x: 0, y: 0, width: 0.8875, height: 1)
        let window = AutoRules.windowOnScreen(frame: frame, screens: screens, drawn: drawn, picture: CGSize(width: 1920, height: 958))
        #expect(window == screens[0])
        // Check Answer's middle in the screenshot (513, 457) is at (578, 514) on screen.
        let button = AutoRules.screenPoint(CGPoint(x: 513.0 / 1920, y: 457.0 / 958), drawn: drawn, window: screens[0])
        #expect(abs((button?.x ?? 0) - 578) < 2 && abs((button?.y ?? 0) - 514) < 2)
        // The see-through strip on the right isn't on screen.
        #expect(AutoRules.screenPoint(CGPoint(x: 0.95, y: 0.5), drawn: drawn, window: screens[0]) == nil)
        // A shape that fits neither the frame nor a screen: unclear, so no clicking.
        #expect(AutoRules.windowOnScreen(frame: frame, screens: screens, drawn: CGRect(x: 0, y: 0, width: 0.6, height: 1),
                                         picture: CGSize(width: 1920, height: 958)) == nil)
    }

    /// Claude's box places decode; history saved before Auto mode (no places) still decodes.
    @Test func boxPlacesDecode() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let new = try decoder.decode(Analysis.AnswerBox.self, from: Data("""
            {"label": "x =", "suffix": "", "answer_latex": "5", "answer_plain": "5", "x": 0.4, "y": 0.55}
            """.utf8))
        #expect(new.position == CGPoint(x: 0.4, y: 0.55))
        let old = try decoder.decode(Analysis.AnswerBox.self, from: Data("""
            {"label": "x =", "suffix": "", "answer_latex": "5", "answer_plain": "5"}
            """.utf8))
        #expect(old.position == nil)
        let menu = try decoder.decode(Analysis.AnswerBox.self, from: Data("""
            {"label": "", "suffix": "", "answer_latex": "Decay", "answer_plain": "", "kind": "dropdown", "x": 0.3, "y": 0.6}
            """.utf8))
        #expect(menu.isDropdown && !old.isDropdown)
    }
}
