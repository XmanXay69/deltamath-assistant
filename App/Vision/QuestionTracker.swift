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
        for (from, to) in [("−", "-"), ("–", "-"), ("—", "-"), ("×", "x"), ("·", "*"), ("’", "'")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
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

    /// Anchor lines that are no longer on screen.
    static func missingLines(anchor: Set<String>, now: Set<String>) -> Set<String> {
        anchor.subtracting(now)
    }

    /// True when the question that was solved is still the one on screen.
    static func sameQuestion(anchor: Set<String>, now: Set<String>) -> Bool {
        missingLines(anchor: anchor, now: now).isEmpty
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
