//
//  Verifier.swift
//  The app's own checking of a solution, done without Claude:
//    1. Works out every check Claude wrote (substituting the answer back in,
//       comparing a factored form with the original, rounding...).
//    2. Compares the answers with the independent second solve.
//    3. Looks at the answer format (simplest form, decimal places).
//    4. Decides how confident to be, and says why.
//
//  Nothing here trusts Claude's arithmetic: every number is recomputed.
//

import Foundation

nonisolated enum Verifier {

    /// Checks one solution. `crossCheck` is the second solve (nil if it was
    /// turned off or failed), `reconciled` says a third call settled a disagreement.
    /// `looseDropdowns` (Positive Physics): the dropdowns' choices were hidden from both
    /// solves, so a different guess for one only makes it unclear; the app reads the
    /// real choices before picking.
    static func verify(_ analysis: Analysis, crossCheck: CrossCheck?, crossCheckRan: Bool,
                       reconciled: Bool = false, looseDropdowns: Bool = false) -> Verification {
        let results = analysis.checks.map(run)
        let (agreement, detail) = compare(analysis, crossCheck, ran: crossCheckRan, looseDropdowns: looseDropdowns)
        return Verification(checks: results, agreement: agreement, agreementDetail: detail,
                            crossCheck: crossCheck, reconciled: reconciled,
                            formatNotes: formatNotes(analysis))
    }

    // MARK: - 1. Checks

    static func run(_ check: Check) -> CheckResult {
        func result(_ outcome: CheckResult.Outcome, _ detail: String) -> CheckResult {
            CheckResult(check: check, outcome: outcome, detail: detail)
        }
        do {
            switch check.kind {
            case .substitute:
                let statement = try Calculator.parseStatement(check.left)
                guard !statement.relations.isEmpty else {
                    return result(.couldNotEvaluate, "The statement has no = or < to check")
                }
                var values: [String: Double] = [:]
                for value in check.values {
                    values[value.name] = try Calculator.evaluate(Calculator.parse(value.value), angle: check.angle)
                }
                let sides = try statement.parts.map { try Calculator.evaluate($0, values, angle: check.angle) }
                let ok = try Calculator.holds(statement, values, angle: check.angle)
                let shown = sides.map(format).joined(separator: " vs ")
                return result(ok ? .passed : .failed, ok ? "Both sides work out: \(shown)" : "Doesn't hold: \(shown)")

            case .equivalent:
                let left = try Calculator.parse(check.left), right = try Calculator.parse(check.right)
                switch Calculator.equivalent(left, right, angle: check.angle) {
                case true?: return result(.passed, "Equal for every value tried")
                case false?: return result(.failed, "Different for some values")
                case nil: return result(.couldNotEvaluate, "Undefined everywhere it was tried")
                }

            case .value:
                let left = try Calculator.parse(check.left), right = try Calculator.parse(check.right)
                if !left.variables.subtracting(["pi", "e"]).isEmpty || !right.variables.subtracting(["pi", "e"]).isEmpty {
                    let same = Calculator.equivalent(left, right, angle: check.angle)
                    return result(same == true ? .passed : (same == false ? .failed : .couldNotEvaluate),
                                  same == true ? "Equal for every value tried" : "Different for some values")
                }
                let a = try Calculator.evaluateItems(left, angle: check.angle)
                let b = try Calculator.evaluateItems(right, angle: check.angle)
                let ok = a.count == b.count && zip(a, b).allSatisfy { Calculator.nearlyEqual($0, $1) }
                let shown = "\(a.map(format).joined(separator: ", ")) vs \(b.map(format).joined(separator: ", "))"
                return result(ok ? .passed : .failed, ok ? "Both are \(a.map(format).joined(separator: ", "))" : shown)

            case .rounding:
                let exact = try Calculator.evaluate(Calculator.parse(check.left), angle: check.angle)
                let given = try Calculator.evaluate(Calculator.parse(check.right), angle: check.angle)
                let places = max(0, min(check.places, 10))
                let scale = pow(10, Double(places))
                let rounded = (exact * scale).rounded(.toNearestOrAwayFromZero) / scale
                let ok = Calculator.nearlyEqual(rounded, given)
                return result(ok ? .passed : .failed,
                              "\(format(exact)) rounds to \(String(format: "%.\(places)f", rounded))" + (ok ? "" : ", not \(format(given))"))
            }
        } catch let error as MathError {
            return result(.couldNotEvaluate, error.message)
        } catch {
            return result(.couldNotEvaluate, error.localizedDescription)
        }
    }

    // MARK: - 2. The second solve

    static func compare(_ analysis: Analysis, _ cross: CrossCheck?, ran: Bool,
                        looseDropdowns: Bool = false) -> (Verification.Agreement, String) {
        guard ran else { return (.notRun, "Second solve is off") }
        guard let cross else { return (.notRun, "The second solve didn't finish") }
        guard cross.readable else { return (.unclear, "The second solve couldn't read the question") }

        switch analysis.answerKind {
        case .multipleChoice, .selectAll, .dropdown:
            if !analysis.choices.isEmpty || !cross.correctChoiceLabels.isEmpty {
                let mine = Set(analysis.correctChoices.map { simplifiedLabel($0.label) })
                let theirs = Set(cross.correctChoiceLabels.map(simplifiedLabel))
                if !mine.isEmpty || !theirs.isEmpty {
                    return mine == theirs
                        ? (.agrees, "Second solve picked the same choice")
                        : (.disagrees, "Second solve picked \(cross.correctChoiceLabels.joined(separator: ", "))")
                }
            }
        default:
            break
        }

        if analysis.boxes.isEmpty && cross.boxes.isEmpty {
            // Graph or other answers: compare the summaries as text.
            let same = Latex.normalized(analysis.finalAnswer) == Latex.normalized(cross.finalAnswer)
            return same ? (.agrees, "Second solve got the same answer") : (.unclear, "Second solve: \(cross.finalAnswer)")
        }
        guard analysis.boxes.count == cross.boxes.count else {
            return (.disagrees, "Second solve found \(cross.boxes.count) answer box(es), not \(analysis.boxes.count)")
        }
        var dropdownDifference: String?
        for (index, (mine, theirs)) in zip(analysis.boxes, cross.boxes).enumerated() where !answersMatch(mine, theirs) {
            let name = analysis.boxes.count > 1 ? "box \(index + 1)" : "the answer"
            // Positive Physics: measured numbers, so the same number to within rounding (1%) agrees.
            if looseDropdowns, let x = number(mine), let y = number(theirs),
               abs(x - y) <= 0.01 * max(abs(x), abs(y)) { continue }
            if looseDropdowns && (mine.isDropdown || theirs.isDropdown) {
                dropdownDifference = dropdownDifference
                    ?? "Second solve expected \(theirs.answerLatex) for \(name) (the real choices are read before picking)"
                continue
            }
            return (.disagrees, "Second solve got \(theirs.answerPlain.isEmpty ? theirs.answerLatex : theirs.answerPlain) for \(name)")
        }
        if let dropdownDifference { return (.unclear, dropdownDifference) }
        return (.agrees, analysis.boxes.count > 1 ? "Second solve got the same \(analysis.boxes.count) answers" : "Second solve got the same answer")
    }

    /// A box's answer as a number (it may be a calculation like 31.2/26.4), or nil.
    static func number(_ box: Analysis.AnswerBox) -> Double? {
        guard let text = calculatorForm(box), let expr = try? Calculator.parse(text),
              let value = try? Calculator.evaluate(expr), value.isFinite else { return nil }
        return value
    }

    /// Whether two answers for the same box mean the same thing.
    static func answersMatch(_ a: Analysis.AnswerBox, _ b: Analysis.AnswerBox) -> Bool {
        if a.isDropdown || b.isDropdown {
            // Words in a menu: the same words, or one inside the other ("Sinks" and "It sinks").
            func words(_ text: String) -> String {
                text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
            }
            let x = words(a.answerLatex), y = words(b.answerLatex)
            if x == y { return true }
            if !x.isEmpty, !y.isEmpty, x.count > 1, y.count > 1, x.contains(y) || y.contains(x) { return true }
        }
        if let x = calculatorForm(a), let y = calculatorForm(b), let same = sameMeaning(x, y) {
            return same
        }
        return Latex.normalized(a.answerLatex) == Latex.normalized(b.answerLatex)
    }

    /// Two answers in LaTeX (for example what was typed and what a box shows).
    static func latexMatches(_ a: String, _ b: String) -> Bool {
        if let x = Latex.calculatorText(Latex.parse(a)), let y = Latex.calculatorText(Latex.parse(b)),
           let same = sameMeaning(x, y) {
            return same
        }
        return Latex.normalized(a) == Latex.normalized(b)
    }

    static func calculatorForm(_ box: Analysis.AnswerBox) -> String? {
        let plain = box.answerPlain.trimmingCharacters(in: .whitespaces)
        if !plain.isEmpty, (try? Calculator.parseStatement(plain)) != nil { return plain }
        return Latex.calculatorText(Latex.parse(box.answerLatex))
    }

    /// nil when the calculator can't read one of them.
    static func sameMeaning(_ x: String, _ y: String) -> Bool? {
        guard let a = try? Calculator.parseStatement(x), let b = try? Calculator.parseStatement(y) else { return nil }
        if a.relations != b.relations {
            // "5 >= x" is the same as "x <= 5".
            let flipped = Statement(parts: b.parts.reversed(), relations: b.relations.reversed().map(flip))
            guard a.relations == flipped.relations else { return false }
            return zip(a.parts, flipped.parts).allSatisfy { sameExpression($0, $1, x, y) }
        }
        return zip(a.parts, b.parts).allSatisfy { sameExpression($0, $1, x, y) }
    }

    private static func sameExpression(_ a: Expr, _ b: Expr, _ sourceA: String, _ sourceB: String) -> Bool {
        let free = a.variables.union(b.variables).subtracting(["pi", "e"])
        if free.isEmpty, let x = try? Calculator.evaluateItems(a), let y = try? Calculator.evaluateItems(b) {
            if x.count == y.count, zip(x, y).allSatisfy({ Calculator.nearlyEqual($0, $1, relative: 1e-7) }) { return true }
            // "2, -3" and "-3, 2" are the same list of solutions (but (2, 3) and (3, 2) are different points).
            let bracketed = [sourceA, sourceB].contains { $0.trimmingCharacters(in: .whitespaces).first.map { "([".contains($0) } ?? false }
            if !bracketed, x.count == y.count, x.count > 1 {
                return zip(x.sorted(), y.sorted()).allSatisfy { Calculator.nearlyEqual($0, $1, relative: 1e-7) }
            }
            return false
        }
        return Calculator.equivalent(a, b) ?? false
    }

    private static func flip(_ relation: Relation) -> Relation {
        switch relation {
        case .less: return .greater
        case .lessOrEqual: return .greaterOrEqual
        case .greater: return .less
        case .greaterOrEqual: return .lessOrEqual
        case .equal, .notEqual: return relation
        }
    }

    private static func simplifiedLabel(_ label: String) -> String {
        label.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    // MARK: - 3. Answer format

    static func formatNotes(_ analysis: Analysis) -> [String] {
        var notes: [String] = []
        let wanted = decimalPlaces(in: analysis.instructions + " " + analysis.questionText)
        for (index, box) in analysis.boxes.enumerated() {
            let name = analysis.boxes.count > 1 ? "Box \(index + 1)" : "The answer"
            for (top, bottom) in integerFractions(Latex.parse(box.answerLatex)) where gcd(top, bottom) > 1 {
                let g = gcd(top, bottom)
                notes.append("\(name) has \(top)/\(bottom), which simplifies to \(top / g)/\(bottom / g)")
            }
            if let wanted, let places = decimalPlaces(ofNumbersIn: box.answerPlain.isEmpty ? Latex.linearText(Latex.parse(box.answerLatex)) : box.answerPlain),
               places > wanted {
                notes.append("\(name) has \(places) decimal places, but the question asks for \(wanted)")
            }
        }
        return notes
    }

    /// "Round to the nearest tenth" → 1. nil when the question doesn't say.
    static func decimalPlaces(in text: String) -> Int? {
        let lower = text.lowercased()
        let table: [(String, Int)] = [
            ("nearest thousandth", 3), ("nearest hundredth", 2), ("nearest tenth", 1),
            ("nearest whole number", 0), ("nearest integer", 0), ("nearest whole", 0),
            ("three decimal places", 3), ("two decimal places", 2), ("one decimal place", 1),
            ("3 decimal places", 3), ("2 decimal places", 2), ("1 decimal place", 1),
        ]
        return table.first { lower.contains($0.0) }?.1
    }

    /// The most decimal places among the numbers in an answer, or nil if it has none.
    static func decimalPlaces(ofNumbersIn text: String) -> Int? {
        let matches = text.matches(of: /\d*\.(\d+)/)
        guard !matches.isEmpty else { return nil }
        return matches.map { $0.1.count }.max()
    }

    static func integerFractions(_ list: TeXList) -> [(Int, Int)] {
        var found: [(Int, Int)] = []
        for piece in list {
            switch piece {
            case .fraction(let a, let b):
                if let top = Int(Latex.plainText(a)), let bottom = Int(Latex.plainText(b)), bottom != 0 {
                    found.append((abs(top), abs(bottom)))
                }
                found += integerFractions(a) + integerFractions(b)
            case .squareRoot(let a), .superscript(let a), .subscriptText(let a), .group(let a):
                found += integerFractions(a)
            case .root(let n, let a):
                found += integerFractions(n) + integerFractions(a)
            default:
                break
            }
        }
        return found
    }

    static func gcd(_ a: Int, _ b: Int) -> Int {
        var (x, y) = (abs(a), abs(b))
        while y != 0 { (x, y) = (y, x % y) }
        return max(x, 1)
    }

    // MARK: - 4. Confidence

    static func confidence(_ analysis: Analysis, _ verification: Verification) -> (Confidence, [String]) {
        guard analysis.readable else {
            return (.low, ["Couldn't read the question: \(analysis.unreadableReason)"])
        }
        var level = Confidence.high
        var reasons: [String] = []
        func cap(_ limit: Confidence, _ reason: String) {
            level = min(level, limit)
            reasons.append(reason)
        }

        let passed = verification.passedChecks.count
        let failed = verification.failedChecks.count
        let total = verification.checks.count
        if failed > 0 {
            cap(.low, "\(failed) of \(total) check\(total == 1 ? "" : "s") failed")
        } else if passed > 0 {
            reasons.append("\(passed) of \(total) check\(total == 1 ? "" : "s") passed")
        }

        switch verification.agreement {
        case .agrees:
            reasons.append(verification.reconciled ? "Settled by a third solve" : verification.agreementDetail)
        case .disagrees:
            cap(.low, verification.agreementDetail)
        case .unclear:
            cap(.medium, verification.agreementDetail)
        case .notRun:
            cap(.medium, verification.agreementDetail)
        }

        let typed = analysis.answerKind == .typed
        if typed && passed == 0 && failed == 0 {
            cap(.medium, total == 0 ? "No checks the app could work out" : "The app couldn't work out the checks")
        }
        if !analysis.ambiguities.trimmingCharacters(in: .whitespaces).isEmpty {
            cap(.medium, "The question could be read more than one way")
        }
        switch analysis.selfConfidence {
        case .low: cap(.low, "Claude wasn't sure")
        case .medium: cap(.medium, "Claude was only fairly sure")
        case .high: break
        }
        if !verification.formatNotes.isEmpty {
            cap(.medium, "The answer format may need a change")
        }
        if analysis.answerKind == .graph {
            cap(.medium, "Graph answers can't be checked by the app")
        }
        return (level, reasons)
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int(value)) }
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
