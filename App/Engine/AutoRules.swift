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
        if analysis.boxes.isEmpty { return .skip("It's answered by picking a choice, so it's left to you.") }
        guard solution.isVerified else {
            return .skip("It isn't verified (\(solution.confidence.label) confidence), so it's left to you.")
        }
        return .go
    }

    /// The words on DeltaMath's Submit button (and the practice page's Check button).
    static let submitLabels: Set<String> = ["submit answer", "submit", "check answer", "check my answer", "check"]

    /// True if a button with this text is the Submit button. Exact words only,
    /// so buttons like "Submit Assignment" or "Check Work Later" never count.
    static func isSubmitLabel(_ text: String) -> Bool {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return submitLabels.contains(words)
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
        let confirms = texts.filter { confirmLabels.contains(words($0.text)) }
        if confirms.count == 1 { return confirms[0].box }
        return submitButton(in: texts)
    }

    /// DeltaMath's "Verify Solution: Are you sure…?" box: its Yes button. Only
    /// while such a question is on screen, and only a button that says just "Yes".
    static func yesButton(in texts: [ScreenText]) -> CGRect? {
        let asking = texts.contains {
            let line = words($0.text)
            return line.contains("are you sure") || line.contains("verify solution") || line.contains("verify your")
                || line.contains("submit this answer")
        }
        guard asking else { return nil }
        let yes = texts.filter { ["yes", "yes submit", "yes i m sure", "yes im sure"].contains(words($0.text)) }
        return yes.count == 1 ? yes[0].box : nil
    }

    private static func words(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// How far apart (as a fraction of the picture) the two solves may place the same box.
    static let positionTolerance = 0.04

    /// Where to click to put the cursor in the first answer box: the middle of
    /// the places both solves gave. Nil if either is missing or they don't agree.
    static func firstBoxPoint(_ solution: Solution) -> CGPoint? {
        guard let first = solution.analysis.boxes.first, let second = solution.verification.crossCheck?.boxes.first,
              let a = first.position, let b = second.position else { return nil }
        guard abs(a.x - b.x) <= positionTolerance, abs(a.y - b.y) <= positionTolerance else { return nil }
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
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
