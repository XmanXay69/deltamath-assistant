//
//  Analysis.swift
//  What Claude sends back about a question, and what the app works out
//  from it (checks, the second opinion, confidence).
//
//  Claude answers in JSON that has to match the schemas in Prompts.swift, so
//  these types decode it directly. Everything is plain data, which also lets
//  the history keep a copy of each solution.
//

import CoreGraphics
import Foundation

/// The topics DeltaMath Assistant sorts questions into.
nonisolated enum Topic: String, Codable, Sendable, CaseIterable {
    case linearEquations = "Linear equations"
    case quadraticEquations = "Quadratic equations"
    case systemsOfEquations = "Systems of equations"
    case inequalities = "Inequalities"
    case exponentsAndRadicals = "Exponents and radicals"
    case polynomials = "Polynomials"
    case factoring = "Factoring"
    case functions = "Functions"
    case graphs = "Graph interpretation"
    case geometry = "Geometry"
    case trigonometry = "Trigonometry"
    case statistics = "Statistics and probability"
    case arithmetic = "Arithmetic and fractions"
    case physics = "Physics"
    case other = "Other"
}

/// How the question wants its answer.
nonisolated enum AnswerKind: String, Codable, Sendable {
    case typed            // one or more answer boxes
    case multipleChoice = "multiple_choice"
    case selectAll = "select_all"
    case graph            // plot points or draw a line on a graph
    case dropdown
    case other
}

/// Claude's full reading and solution of one question.
nonisolated struct Analysis: Codable, Equatable, Sendable {
    /// False when something important couldn't be read; then nothing else is trusted.
    var readable: Bool
    var unreadableReason: String
    var isMathQuestion: Bool
    var topic: Topic
    var subtopic: String
    var course: String                  // "Algebra 1", "Geometry"...
    /// The question as written on screen, with Unicode math (x², √, ≤, −).
    var questionText: String
    var questionLatex: String
    /// Directions about the answer shown on screen, like "Round to the nearest tenth".
    var instructions: String
    var answerKind: AnswerKind
    var boxes: [AnswerBox]
    var choices: [Choice]
    var graphInstructions: String
    var method: String
    var steps: [Step]
    var finalAnswer: String
    /// How DeltaMath expects the answer to be entered.
    var answerFormat: String
    var checks: [Check]
    /// Anything that could be read more than one way. Empty when there's nothing.
    var ambiguities: String
    var selfConfidence: SelfConfidence

    nonisolated struct AnswerBox: Codable, Equatable, Sendable {
        /// The text just before the box on screen, like "x =" (empty if none).
        var label: String
        /// The text just after the box, like "°" or "cm" (empty if none).
        var suffix: String
        /// The answer to type, in LaTeX, without the label or suffix.
        var answerLatex: String
        /// The same answer in calculator syntax, for checking (empty if it isn't a number or expression).
        var answerPlain: String
        /// Where the box's middle is in the screenshot, as fractions of its width and
        /// height from the top-left (Auto mode clicks there). Missing in older history.
        var x: Double? = nil
        var y: Double? = nil
        /// "dropdown" for a menu to pick from (answerLatex is then the choice's words), else typed.
        var kind: String? = nil

        var isDropdown: Bool { kind == "dropdown" }

        var position: CGPoint? {
            guard let x, let y, (0...1).contains(x), (0...1).contains(y) else { return nil }
            return CGPoint(x: x, y: y)
        }
    }

    nonisolated struct Choice: Codable, Equatable, Sendable {
        var label: String       // "A", "B"… or the position "1st"
        var text: String
        var correct: Bool
        /// Where to click to pick it, as fractions of the screenshot (Auto mode clicks there).
        var x: Double? = nil
        var y: Double? = nil

        var position: CGPoint? {
            guard let x, let y, (0...1).contains(x), (0...1).contains(y) else { return nil }
            return CGPoint(x: x, y: y)
        }
    }

    nonisolated struct Step: Codable, Equatable, Sendable {
        var title: String
        /// The math for this step, in Unicode (one line per line of work).
        var math: String
        var explanation: String
    }

    nonisolated enum SelfConfidence: String, Codable, Sendable {
        case high, medium, low
    }

    var correctChoices: [Choice] { choices.filter(\.correct) }
}

/// A claim the app can work out by itself, written in calculator syntax.
nonisolated struct Check: Codable, Equatable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case substitute    // put values into a statement: "3x+5 = 20" with x = 5
        case equivalent    // two expressions are the same: "(x+2)(x-3)" and "x^2-x-6"
        case value         // two numbers are equal: "sqrt(50)" and "5sqrt(2)"
        case rounding      // an exact value rounds to the answer: "sqrt(2)" → "1.41" at 2 places
    }

    var kind: Kind
    var description: String
    /// For substitute: the statement (with its = or <). For the others: the left side.
    var left: String
    /// The right side (empty for substitute).
    var right: String
    /// For substitute: the values to put in, like [x = 5].
    var values: [Value]
    /// For rounding: decimal places (0 for whole numbers).
    var places: Int
    var angle: AngleUnit

    nonisolated struct Value: Codable, Equatable, Sendable {
        var name: String
        var value: String
    }
}

/// The independent second solve: only the answers.
nonisolated struct CrossCheck: Codable, Equatable, Sendable {
    var readable: Bool
    var boxes: [Analysis.AnswerBox]
    var correctChoiceLabels: [String]
    var finalAnswer: String
}

// MARK: - What the app works out

/// The result of working out one check.
nonisolated struct CheckResult: Codable, Equatable, Sendable {
    nonisolated enum Outcome: String, Codable, Sendable {
        case passed, failed, couldNotEvaluate
    }
    var check: Check
    var outcome: Outcome
    var detail: String
}

/// Everything the app found out about a solution.
nonisolated struct Verification: Codable, Equatable, Sendable {
    nonisolated enum Agreement: String, Codable, Sendable {
        case agrees          // the second solve got the same answers
        case disagrees
        case notRun          // turned off in Settings, or not possible
        case unclear         // the second solve couldn't read the question
    }

    var checks: [CheckResult]
    var agreement: Agreement
    var agreementDetail: String
    var crossCheck: CrossCheck?
    var reconciled: Bool          // a third call settled a disagreement
    var formatNotes: [String]     // e.g. "3/6 isn't in simplest form"

    var failedChecks: [CheckResult] { checks.filter { $0.outcome == .failed } }
    var passedChecks: [CheckResult] { checks.filter { $0.outcome == .passed } }
}

nonisolated enum Confidence: String, Codable, Sendable, Comparable {
    case low, medium, high

    static func < (a: Confidence, b: Confidence) -> Bool {
        let order: [Confidence] = [.low, .medium, .high]
        return order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }

    var label: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }
}

/// A finished question: Claude's solution plus the app's own checking.
nonisolated struct Solution: Codable, Equatable, Sendable {
    var analysis: Analysis
    var verification: Verification
    var confidence: Confidence
    /// Why the confidence is what it is, in a few words each.
    var reasons: [String]
    var model: String
    var seconds: Double

    /// "Verified" means: the app's own checks passed and nothing disagreed.
    var isVerified: Bool {
        confidence == .high
    }
}
