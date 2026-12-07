//
//  QuestionTracker.swift
//  Telling "the same question, you just typed something" apart from "a new
//  question appeared", without asking Claude.
//
//  When a question is solved, the app keeps the lines of text it read on
//  screen (with Apple's on-device text recognition) as an "anchor". After
//  every change it reads the screen again:
//    - If every anchor line that has a number or math in it is still there,
//      it's the same question: typing an answer or a "Correct!" message only
//      ADDS lines. Nothing is sent to Claude.
//    - If one is gone (like "3x + 5 = 20" became "4x + 7 = 31"), it may be a
//      new question, so the app looks closer. Questions of the same type
//      often differ only in their numbers, which is why lines with numbers count.
//  Lines that change by themselves (clocks, timers) are ignored.
//

import Foundation

/// What DeltaMath said about an answer.
nonisolated enum Feedback: String, Codable, Sendable {
    case accepted, rejected

    var label: String { self == .accepted ? "Accepted" : "Marked wrong" }
}

nonisolated enum QuestionTracker {

    /// Lowercase, no spaces, one kind of minus sign, so the same text reads the same twice.
    static func normalize(_ line: String) -> String {
        var text = line.lowercased()
        // Bullets used as separators ("Problem 7 of 15 • Systems") read as "•" or "-".
        for (from, to) in [("−", "-"), ("–", "-"), ("—", "-"), ("•", "-"), ("∙", "-"), ("×", "x"), ("·", "*"), ("’", "'")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        // A small superscript after a unit ("cm³") is read as °, ®, º, » or * from one look
        // to the next: leave those out so "g/cm°" and "g/cm®" are the same line.
        text = text.filter { !"°®º»«©™".contains($0) }
        text = text.replacing(/([a-z])\*(?=\)|$)/) { "\($0.output.1)" }
        return text.filter { !$0.isWhitespace }
    }

    /// The lines worth watching: they have a number or math in them, and aren't a clock.
    static func significantLines(_ lines: [String]) -> Set<String> {
        var result = Set<String>()
        for line in lines {
            let text = normalize(line)
            guard text.count >= 2 else { continue }
            guard text.contains(where: { $0.isNumber || "=+<>^/√π≤≥".contains($0) }) else { continue }
            if text.contains(/\d{1,2}:\d{2}/) { continue }  // 4:05, 12:30:01
            result.insert(text)
        }
        return result
    }

    /// The text without the browser's own bars: tabs, the address bar and the
    /// bookmarks bar under it. Their titles and icons read a little differently
    /// in every screenshot (an icon becomes "6"), which would look like a new
    /// question. Everything down to the address line, plus a bookmarks bar's
    /// height below it, is left out. With no address line in sight, nothing is.
    static func withoutBrowserBars(_ texts: [ScreenText]) -> [ScreenText] {
        let address = texts.filter { $0.box.maxY < 0.3 && looksLikeAddress($0.text) }.min { $0.box.minY < $1.box.minY }
        guard let address else { return texts }
        let barsEnd = address.box.maxY + 2.6 * address.box.height
        return texts.filter { $0.box.midY > barsEnd }
    }

    /// "deltamath.com/app/…", "https://…", "127.0.0.1:8765/…"
    static func looksLikeAddress(_ text: String) -> Bool {
        let text = text.lowercased().filter { !$0.isWhitespace }
        if text.contains("://") { return true }
        return text.contains(/^[^a-z0-9]{0,3}([a-z0-9-]+\.)+(com|org|net|edu|io|app|gov|us|co)(\/|:|$)/)
            || text.contains(/^[^0-9]{0,3}\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(:\d+)?\//)
            || text.contains(/^[^a-z]{0,3}localhost:\d+/)
    }

    /// Anchor lines that are no longer on screen.
    static func missingLines(anchor: Set<String>, now: Set<String>) -> Set<String> {
        anchor.subtracting(now)
    }

    /// True when the question that was solved is still the one on screen: every
    /// line with numbers and math in it (an equation) is still there, exactly. Of the
    /// other lines ("Problem 7 of 15", a box label like "x ="), up to a third may read
    /// differently: text recognition sometimes misreads or misses small text.
    static func sameQuestion(anchor: Set<String>, now: Set<String>) -> Bool {
        let missing = missingLines(anchor: anchor, now: now)
        if missing.contains(where: isEquation) { return false }
        let others = anchor.filter { !isEquation($0) }
        return Double(missing.count) <= Double(others.count) / 3
    }

    /// Math with numbers in it: "2x+3y=12", "x^2-4". (A label like "x=" has none.)
    static func isEquation(_ line: String) -> Bool {
        hasMath(line) && line.contains(where: \.isNumber)
    }

    /// A line with an equation, inequality, exponent, fraction or root in it.
    static func hasMath(_ line: String) -> Bool {
        line.contains { "=+<>^/√π≤≥".contains($0) }
    }

    /// Whether new lines on screen say the answer was right or wrong.
    /// "Incorrect" contains "correct", so the wrong-answer words are checked first.
    static func feedback(in newLines: [String]) -> Feedback? {
        let text = newLines.map { $0.lowercased() }.joined(separator: " \n ")
        let rejected = ["incorrect", "not correct", "wrong", "try again", "not quite", "correct answer is",
                        "correct answer was", "answer was"]
        if rejected.contains(where: { text.contains($0) }) { return .rejected }
        let accepted = ["correct!", "correct.", "great job", "well done", "nice work", "that's right", "correct"]
        if accepted.contains(where: { text.contains($0) }) { return .accepted }
        return nil
    }

    /// The lines on screen now that weren't there when the question was solved.
    static func addedLines(anchor: [String], now: [String]) -> [String] {
        let before = Set(anchor.map(normalize))
        return now.filter { !before.contains(normalize($0)) }
    }
}
