//
//  AutoRules.swift
//  The decisions behind Auto mode, kept apart from the clicking and typing so
//  they can be tested:
//    - whether a solution may be typed and submitted by itself (only answers
//      the app verified: both solves agree, every check passed, nothing ambiguous),
//    - where the first answer box is (both solves must agree on its place),
//    - where DeltaMath's Submit button is (its exact words, found once on screen),
//    - where a spot in a screenshot is on the screen (full-screen windows included).
//
//  Positions are fractions of the window picture, measured from its top-left
//  corner (0…1), so they don't depend on the picture's size.
//

import CoreGraphics
import Foundation

/// A line of text read from a screenshot, and where it is (fractions, from the top-left).
nonisolated struct ScreenText: Equatable, Sendable {
    var text: String
    var box: CGRect
    /// For a short line (2 to 4 words), each word and where it is: two buttons side
    /// by side ("No  Yes") are sometimes read as one line.
    var words: [ScreenText] = []
}

nonisolated enum AutoRules {

    enum Decision: Equatable, Sendable {
        case go
        case skip(String)   // why it's left to you
    }

    /// May Auto mode type and submit this solution?
    static func decision(for solution: Solution, entered: Bool, feedback: Feedback?) -> Decision {
        let analysis = solution.analysis
        if feedback != nil { return .skip("This question was already answered.") }
        if entered { return .skip("This answer was already typed.") }
        if analysis.answerKind == .graph { return .skip("It's answered on a graph, so it's left to you.") }
        if analysis.boxes.isEmpty {
            // Multiple choice: clicked when Claude said where every correct choice is.
            let correct = analysis.correctChoices
            if correct.isEmpty || correct.contains(where: { $0.position == nil }) {
                return .skip("Couldn't tell which choice to click, so it's left to you.")
            }
        }
        if !analysis.readable { return .skip("The question couldn't be read, so it's left to you.") }
        // Any confidence goes (you asked it to breeze through). If the site marks it
        // wrong, Auto mode solves it again and tries once more where it can.
        return .go
    }

    /// The words on DeltaMath's Submit button (and the practice page's Check button).
    static let submitLabels: Set<String> = ["submit answer", "submit", "check answer", "check my answer", "check"]

    /// True if a button with this text is the Submit button. Exact words only,
    /// so buttons like "Submit Assignment" or "Check Work Later" never count.
    static func isSubmitLabel(_ text: String) -> Bool {
        matches(text, submitLabels)
    }

    /// True if the text is one of the labels, allowing one misread letter in each
    /// word of 5 letters or more (text recognition reads "Problem" as "Probler"
    /// on a squeezed full-screen picture). Short words must match exactly.
    static func matches(_ text: String, _ labels: Set<String>) -> Bool {
        let read = words(text).split(separator: " ").map(String.init)
        return labels.contains { label in
            let wanted = label.split(separator: " ").map(String.init)
            guard wanted.count == read.count else { return false }
            return zip(wanted, read).allSatisfy { want, got in
                want == got || (want.count >= 5 && editDistance(want, got) <= 1)
            }
        }
    }

    /// The number of single-letter changes between two words.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }

    /// The Submit button in the text read from the screen: the one line that's
    /// exactly a Submit label. Nil if there's none, or more than one (then it's unclear which).
    static func submitButton(in texts: [ScreenText]) -> CGRect? {
        let matches = texts.filter { isSubmitLabel($0.text) }
        return matches.count == 1 ? matches[0].box : nil
    }

    /// The words on a "make sure" button DeltaMath may show after the first Submit click.
    static let confirmLabels: Set<String> = ["confirm", "confirm answer", "confirm submit", "yes submit", "submit anyway"]

    /// The button to press the second time: a confirm button if one appeared, else Submit again.
    static func secondSubmitButton(in texts: [ScreenText]) -> CGRect? {
        if let yes = yesButton(in: texts) { return yes }
        let confirms = texts.filter { matches($0.text, confirmLabels) }
        if confirms.count == 1 { return confirms[0].box }
        return submitButton(in: texts)
    }

    /// The button to go on after a Correct answer: Next Problem, or Next Section at the
    /// end of a section (exact words, once on screen; Next Problem first if both show).
    static func nextProblemButton(in texts: [ScreenText]) -> CGRect? {
        for labels: Set<String> in [["next problem", "next question"], ["next section"]] {
            let found = texts.filter { matches($0.text, labels) }
            if found.count == 1 { return found[0].box }
        }
        return nil
    }

    /// Where to read again, zoomed in, for the Yes and No buttons: around and below
    /// the "Are you sure…?" question (nil if there's no such question on screen).
    static func confirmButtonsArea(in texts: [ScreenText]) -> CGRect? {
        let asking = QuestionTracker.withoutBrowserBars(texts).filter {
            let line = words($0.text)
            return line.contains("sure") || line.contains("verify") || line.contains("submit this") || line.contains("confirm")
        }
        guard let top = asking.map(\.box).reduce(nil, { ($0 ?? $1).union($1) }) else { return nil }
        return CGRect(x: top.minX - 0.15, y: top.minY, width: top.width + 0.30, height: top.height + 0.28)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// DeltaMath's "Verify Solution: Are you sure…?" box: its Yes button. Only
    /// while such a question is on screen, and only a button that says just "Yes".
    static func yesButton(in texts: [ScreenText]) -> CGRect? {
        let asking = QuestionTracker.withoutBrowserBars(texts).contains {
            let line = words($0.text)
            return line.contains("sure") || line.contains("verify") || line.contains("submit this")
                || line.contains("confirm")
        }
        guard asking else { return nil }
        let yesWords: Set<String> = ["yes", "yes submit", "yes i m sure", "yes im sure"]
        var yes = texts.filter { yesWords.contains(words($0.text)) }.map(\.box)
        // "No  Yes" read as one line: the Yes word inside it.
        if yes.isEmpty {
            yes = texts.flatMap(\.words).filter { words($0.text) == "yes" }.map(\.box)
        }
        return yes.count == 1 ? yes[0] : nil
    }

    private static func words(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The number in "Accuracy: 28%" (the first whole number after `word`), or nil.
    static func percent(after word: String, in text: String) -> Int? {
        guard let range = text.lowercased().range(of: word) else { return nil }
        let digits = text[range.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    /// How far apart (as a fraction of the picture) the two solves may place the same box.
    static let positionTolerance = 0.04

    /// The first box you type into (dropdowns are set by clicking), or nil if there's none.
    static func firstTypedIndex(_ solution: Solution) -> Int? {
        solution.analysis.boxes.firstIndex { !$0.isDropdown }
    }

    /// Where box `index` is: the middle of the places both solves gave when they agree,
    /// otherwise where the first solve saw it.
    static func boxPoint(_ solution: Solution, _ index: Int) -> CGPoint? {
        let boxes = solution.analysis.boxes
        guard boxes.indices.contains(index), let a = boxes[index].position else { return nil }
        let second = solution.verification.crossCheck?.boxes
        guard let second, second.indices.contains(index), let b = second[index].position,
              abs(a.x - b.x) <= positionTolerance, abs(a.y - b.y) <= positionTolerance else { return a }
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    /// Where to click to put the cursor in the first box you type into.
    /// (After the click, the app checks the cursor really is in an answer box.)
    static func firstBoxPoint(_ solution: Solution) -> CGPoint? {
        firstTypedIndex(solution).flatMap { boxPoint(solution, $0) }
    }

    /// In an open dropdown menu: the choice with the answer's words (one misread
    /// letter allowed in longer words). Nil if it's not there, or there twice.
    static func option(matching answer: String, in texts: [ScreenText]) -> CGRect? {
        let wanted: Set<String> = [words(answer)]
        let found = texts.filter { matches($0.text, wanted) }
        return found.count == 1 ? found[0].box : nil
    }

    /// In an open menu: the one choice whose words hold the answer's words, or the
    /// other way round ("Particles are packed more tightly" and "The particles are
    /// packed more tightly."). Nil if none or more than one do.
    static func closestOption(to answer: String, in texts: [ScreenText]) -> CGRect? {
        let wanted = words(answer)
        guard wanted.count > 3 else { return nil }
        let found = texts.filter {
            let read = words($0.text)
            guard read.count > 3 else { return false }
            return " \(read) ".contains(" \(wanted) ") || " \(wanted) ".contains(" \(read) ")
        }
        return found.count == 1 ? found[0].box : nil
    }

    /// The short lines in a picture of an open menu: its choices (for the status line).
    static func menuChoices(_ texts: [ScreenText]) -> [String] {
        texts.map(\.text).filter { $0.split(separator: " ").count <= 4 && $0.count <= 30 }
    }

    /// Does the dropdown at `point` (fractions of the picture) show the answer now?
    /// (A closed dropdown's arrow is often read as a last "v": "Decay v".)
    static func choiceShown(_ answer: String, near point: CGPoint, in texts: [ScreenText]) -> Bool {
        let wanted: Set<String> = [words(answer)]
        return texts.contains {
            guard abs($0.box.midX - point.x) <= 0.12 && abs($0.box.midY - point.y) <= 0.05 else { return false }
            var read = words($0.text).split(separator: " ").map(String.init)
            if read.count > 1, let last = read.last, last.count == 1 { read.removeLast() }   // the arrow
            return matches(read.joined(separator: " "), wanted)
        }
    }

    /// Where the screenshot's picture really is on screen. Usually that's the
    /// window's frame. A full-screen window is different: macOS gives only its
    /// page area as the frame, but the screenshot holds the whole window (toolbar
    /// too), squeezed into the drawn part of the picture. Then it's the screen.
    /// Whichever has the same shape as the drawn part wins; nil if neither does.
    /// - frame, screens: top-left coordinates, in points.
    /// - drawn: the drawn part of the picture (fractions); picture: its size in pixels.
    static func windowOnScreen(frame: CGRect, screens: [CGRect], drawn: CGRect, picture: CGSize) -> CGRect? {
        guard drawn.width > 0, drawn.height > 0, picture.width > 0, picture.height > 0 else { return nil }
        let shape = (drawn.width * picture.width) / (drawn.height * picture.height)
        func sameShape(_ rect: CGRect) -> Bool {
            rect.width > 0 && rect.height > 0 && abs(rect.width / rect.height - shape) / shape < 0.015
        }
        if sameShape(frame) { return frame }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        return screens.first { $0.contains(middle) && $0.contains(frame) && sameShape($0) }
    }

    /// A point in the picture (fractions) on the screen. Nil if it's outside the drawn part.
    static func screenPoint(_ point: CGPoint, drawn: CGRect, window: CGRect) -> CGPoint? {
        let u = (point.x - drawn.minX) / drawn.width
        let v = (point.y - drawn.minY) / drawn.height
        guard (0...1).contains(u), (0...1).contains(v) else { return nil }
        return CGPoint(x: window.minX + u * window.width, y: window.minY + v * window.height)
    }
}
