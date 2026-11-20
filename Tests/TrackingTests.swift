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
}
