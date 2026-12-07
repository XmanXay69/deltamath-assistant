import CoreGraphics
import Foundation
import Testing

/// A plain gray image with an optional dark rectangle, for change detection tests.
func image(width: Int = 800, height: Int = 500, box: CGRect? = nil) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let box {
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(box)
    }
    return context.makeImage()!
}

struct ChangeDetectorTests {
    @Test func sameImageIsNotAChange() throws {
        let a = try #require(ChangeDetector.thumbnail(of: image()))
        let b = try #require(ChangeDetector.thumbnail(of: image()))
        #expect(a.width == 160 && a.height == 100)
        #expect(!ChangeDetector.changed(a, b))
        #expect(ChangeDetector.changed(nil, b))   // nothing to compare with yet
    }

    @Test func aNewBlockOfTextIsAChange() throws {
        let a = try #require(ChangeDetector.thumbnail(of: image()))
        let b = try #require(ChangeDetector.thumbnail(of: image(box: CGRect(x: 100, y: 100, width: 200, height: 40))))
        #expect(ChangeDetector.changed(a, b))
    }

    @Test func aTinyBlinkIsNot() throws {
        // A 2-pixel-wide text cursor in an 800-pixel-wide window disappears in the small copy.
        let a = try #require(ChangeDetector.thumbnail(of: image()))
        let b = try #require(ChangeDetector.thumbnail(of: image(box: CGRect(x: 300, y: 200, width: 2, height: 14))))
        #expect(!ChangeDetector.changed(a, b))
    }

    @Test func aResizedWindowIsAChange() throws {
        let a = try #require(ChangeDetector.thumbnail(of: image(width: 800, height: 500)))
        let b = try #require(ChangeDetector.thumbnail(of: image(width: 800, height: 600)))
        #expect(ChangeDetector.changed(a, b))
    }
}

struct QuestionTrackerTests {
    let question = ["DeltaMath", "Solve for x.", "3x + 5 = 20", "x =", "Submit Answer", "Problem 3 of 10", "12:04"]

    @Test func typingAnAnswerIsTheSameQuestion() {
        let anchor = QuestionTracker.significantLines(question)
        let typed = QuestionTracker.significantLines(question + ["5"])
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: typed))
    }

    @Test func newNumbersAreANewQuestion() {
        let anchor = QuestionTracker.significantLines(question)
        var next = question
        next[2] = "4x + 7 = 31"
        #expect(!QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(next)))
    }

    @Test func clocksDontCount() {
        let anchor = QuestionTracker.significantLines(question)
        var later = question
        later[6] = "12:05"
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(later)))
    }

    @Test func oneMisreadLineOfWordsDoesntCount() {
        let anchor = QuestionTracker.significantLines(question + ["Problem 7 of 15 • System of equations", "Lesson 4", "Unit 2"])
        // The bullet read as a dash: the same line.
        let dash = QuestionTracker.significantLines(question + ["Problem 7 of 15 - System of equations", "Lesson 4", "Unit 2"])
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: dash))
        // One line of words read differently out of four: still the same question.
        let misread = QuestionTracker.significantLines(question + ["Problem 7 of 15 • System of equations", "Lesson 4", "Unit Z2"])
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: misread))
        // But an equation that reads differently is a new question, however few lines changed.
        var next = question + ["Problem 7 of 15 • System of equations", "Lesson 4", "Unit 2"]
        next[2] = "3x + 5 = 26"
        #expect(!QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(next)))
        // And most lines of words changing is a new question too.
        let moved = QuestionTracker.significantLines(Array(question.prefix(5)) + ["Problem 4 of 10", "Problem 8 of 15 • Inequalities", "Lesson 5", "Unit 2"])
        #expect(!QuestionTracker.sameQuestion(anchor: anchor, now: moved))
    }

    @Test func aMissedBoxLabelDoesntCount() {
        let screen = ["Problem 7 of 15", "2x + 3y = 12", "x - y = 1", "x =", "y ="]
        let anchor = QuestionTracker.significantLines(screen)
        // The "x =" label wasn't read this time: still the same question.
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(screen.filter { $0 != "x =" })))
        // A changed equation still is a new one.
        #expect(!QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(["Problem 7 of 15", "2x + 3y = 13", "x - y = 1", "x =", "y ="])))
    }

    @Test func spacingAndMinusSignsDontCount() {
        let anchor = QuestionTracker.significantLines(["2x − 3 = 7"])
        #expect(QuestionTracker.sameQuestion(anchor: anchor, now: QuestionTracker.significantLines(["2x-3=7"])))
    }

    @Test func feedback() {
        #expect(QuestionTracker.feedback(in: ["Correct!"]) == .accepted)
        #expect(QuestionTracker.feedback(in: ["Incorrect"]) == .rejected)
        #expect(QuestionTracker.feedback(in: ["Not quite. The correct answer is 5."]) == .rejected)
        #expect(QuestionTracker.feedback(in: ["Problem 4 of 10"]) == nil)
        #expect(QuestionTracker.addedLines(anchor: question, now: question + ["Correct!"]) == ["Correct!"])
    }

    /// The browser's tabs, address bar and bookmarks are left out (their icons read
    /// as different digits in each screenshot). Lines as read from a full-screen Chrome window.
    @Test func browserBarsAreLeftOut() {
        func line(_ text: String, _ y: Double) -> ScreenText {
            ScreenText(text: text, box: CGRect(x: 0.05, y: y, width: 0.3, height: 0.016))
        }
        let screen = [line("DeltaMath Assistant Practice", 0.012), line("• 127.0.0.1:8765/practice.html?run=28536#q7", 0.05),
                      line("6 Email", 0.088), line("o Home Page - Watc...", 0.088),
                      line("Math Practice", 0.128), line("Problem 7 of 15 • System of equations", 0.128),
                      line("2x + 3y = 12", 0.26), line("x - y = 1", 0.31), line("Check Answer", 0.47)]
        let kept = QuestionTracker.withoutBrowserBars(screen).map(\.text)
        #expect(kept == ["Math Practice", "Problem 7 of 15 • System of equations", "2x + 3y = 12", "x - y = 1", "Check Answer"])
        // No address bar showing (full screen with the toolbar hidden): everything stays.
        #expect(QuestionTracker.withoutBrowserBars(Array(screen.suffix(5))).count == 5)
        // An address-looking line low on the page isn't the address bar.
        #expect(QuestionTracker.withoutBrowserBars([line("Visit deltamath.com/help", 0.6), line("x = 3", 0.7)]).count == 2)
    }

    @Test func addresses() {
        for text in ["deltamath.com/app/student/123", "www.deltamath.com/app", "https://www.deltamath.com", "• 127.0.0.1:8765/practice.html",
                     "localhost:8765/practice.html", "ⓘ deltamath.com"] {
            #expect(QuestionTracker.looksLikeAddress(text), "\(text)")
        }
        for text in ["2x + 3y = 12", "Problem 7 of 15", "Math Practice", "x = 3.5", "Round to 2 decimal places"] {
            #expect(!QuestionTracker.looksLikeAddress(text), "\(text)")
        }
    }

    @Test func unitSuperscriptMisreads() {
        let anchor = QuestionTracker.significantLines(["Water density: 1.00 g/cm°", "(g/cm*)", "Volume: 26.4 cmº"])
        let now = QuestionTracker.significantLines(["Water density: 1.00 g/cm®", "(g/cm»)", "Volume: 26.4 cm°"])
        #expect(QuestionTracker.missingLines(anchor: anchor, now: now).isEmpty)
        #expect(QuestionTracker.normalize("2·3") == "2*3")   // a real times sign stays
    }
}
