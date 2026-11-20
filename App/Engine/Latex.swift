//
//  Latex.swift
//  Reading math written in LaTeX, the notation DeltaMath's answer boxes use.
//
//  Claude writes each answer in LaTeX (for example \frac{3}{4} or x^{2}-1), and
//  DeltaMath's boxes hand their contents back in LaTeX when you copy them. This
//  file reads that notation into a small tree that the app can:
//    - type into a DeltaMath box key by key (Entry/MathKeys.swift),
//    - turn into calculator syntax to check values (MathExpr.swift),
//    - draw nicely on screen (UI/MathText.swift),
//    - write as plain one-line text like "3/4" for ordinary text boxes.
//

import Foundation

/// One piece of a LaTeX formula.
nonisolated indirect enum TeX: Equatable, Sendable {
    case symbol(String)               // "x", "3", "+", "(", "≤", "π"
    case fraction(TeXList, TeXList)   // \frac{top}{bottom}
    case squareRoot(TeXList)          // \sqrt{x}
    case root(TeXList, TeXList)       // \sqrt[n]{x}: index, then radicand
    case superscript(TeXList)         // ^{...}, attached to what comes before
    case subscriptText(TeXList)       // _{...}
    case group(TeXList)               // { ... } with nothing in front
    case text(String)                 // \text{cm}
    case function(String)             // \sin, \log, \ln
}

typealias TeXList = [TeX]

nonisolated enum Latex {

    // MARK: - Reading

    /// Reads LaTeX into a list of pieces. Unknown commands come back as
    /// `.text("\command")`, so nothing is silently dropped.
    static func parse(_ source: String) -> TeXList {
        var reader = Reader(chars: Array(source))
        return reader.readList(until: nil)
    }

    /// Commands that stand for one symbol.
    static let symbols: [String: String] = [
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "le": "≤", "leq": "≤", "leqslant": "≤", "ge": "≥", "geq": "≥", "geqslant": "≥",
        "ne": "≠", "neq": "≠", "lt": "<", "gt": ">", "approx": "≈",
        "pi": "π", "theta": "θ", "alpha": "α", "beta": "β", "infty": "∞",
        "circ": "°", "degree": "°", "angle": "∠", "triangle": "△", "parallel": "∥", "perp": "⊥",
        "cup": "∪", "cap": "∩", "emptyset": "∅", "varnothing": "∅", "in": "∈",
        "ldots": "…", "dots": "…", "cdots": "…", "%": "%", "{": "{", "}": "}",
        "lvert": "|", "rvert": "|", "vert": "|", "mid": "|", "lbrace": "{", "rbrace": "}",
        "lbrack": "[", "rbrack": "]", "langle": "⟨", "rangle": "⟩", "$": "$",
        "sim": "~", "cong": "≅", "overline": "", "therefore": "∴",
    ]

    /// Commands that are just spacing or sizing, which change nothing.
    static let ignored: Set<String> = [
        ",", ";", ":", "!", " ", "quad", "qquad", "displaystyle", "textstyle", "left", "right",
        "big", "Big", "bigl", "bigr", "Bigl", "Bigr", "middle", "limits",
    ]

    static let functionNames: Set<String> = [
        "sin", "cos", "tan", "sec", "csc", "cot", "arcsin", "arccos", "arctan", "ln", "log", "exp",
    ]

    private struct Reader {
        let chars: [Character]
        var i = 0

        mutating func readList(until end: Character?) -> TeXList {
            var list: TeXList = []
            while i < chars.count {
                let c = chars[i]
                if let end, c == end {
                    i += 1
                    return list
                }
                switch c {
                case "\\":
                    list += readCommand()
                case "{":
                    i += 1
                    list.append(.group(readList(until: "}")))
                case "^":
                    i += 1
                    list.append(.superscript(readArgument()))
                case "_":
                    i += 1
                    list.append(.subscriptText(readArgument()))
                case " ", "\t", "\n", "~", "&":
                    i += 1
                case "\u{2212}":
                    list.append(.symbol("-")); i += 1
                default:
                    list.append(.symbol(String(c))); i += 1
                }
            }
            return list
        }

        /// The thing after ^ or _ or a command: {a group} or a single character/command.
        mutating func readArgument() -> TeXList {
            skipSpaces()
            guard i < chars.count else { return [] }
            if chars[i] == "{" {
                i += 1
                return readList(until: "}")
            }
            if chars[i] == "\\" {
                return readCommand()
            }
            defer { i += 1 }
            return [.symbol(String(chars[i]))]
        }

        mutating func skipSpaces() {
            while i < chars.count, chars[i] == " " { i += 1 }
        }

        mutating func readCommand() -> TeXList {
            i += 1  // the backslash
            guard i < chars.count else { return [] }
            var name = ""
            if chars[i].isLetter {
                while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
            } else {
                name = String(chars[i]); i += 1   // \, \{ \% and friends
            }

            switch name {
            case "frac", "dfrac", "tfrac":
                let top = readArgument()
                let bottom = readArgument()
                return [.fraction(top, bottom)]
            case "sqrt":
                skipSpaces()
                if i < chars.count, chars[i] == "[" {
                    i += 1
                    let index = readList(until: "]")
                    return [.root(index, readArgument())]
                }
                return [.squareRoot(readArgument())]
            case "text", "textrm", "mathrm", "textit", "mathit", "textbf", "mathbf", "operatorname", "mbox":
                let inside = readArgument()
                return [.text(Latex.plainText(inside))]
            case "mathbb":
                let inside = Latex.plainText(readArgument())
                return [.symbol(inside == "R" ? "ℝ" : inside)]
            case "left", "right":
                // \left( ... \right): keep the bracket, drop the sizing. \left. means "no bracket".
                skipSpaces()
                guard i < chars.count else { return [] }
                if chars[i] == "." { i += 1; return [] }
                if chars[i] == "\\" { return readCommand() }
                defer { i += 1 }
                return [.symbol(String(chars[i]))]
            default:
                if Latex.ignored.contains(name) { return [] }
                if let symbol = Latex.symbols[name] { return symbol.isEmpty ? [] : [.symbol(symbol)] }
                if Latex.functionNames.contains(name) { return [.function(name)] }
                return [.text("\\" + name)]
            }
        }
    }

    // MARK: - Writing it back out

    /// The characters only, without structure (used inside \text{} and for comparisons).
    static func plainText(_ list: TeXList) -> String {
        list.map { piece -> String in
            switch piece {
            case .symbol(let s), .text(let s), .function(let s): return s
            case .fraction(let a, let b): return plainText(a) + "/" + plainText(b)
            case .squareRoot(let a): return "√" + plainText(a)
            case .root(let n, let a): return plainText(n) + "√" + plainText(a)
            case .superscript(let a): return "^" + plainText(a)
            case .subscriptText(let a): return "_" + plainText(a)
            case .group(let a): return plainText(a)
            }
        }.joined()
    }

    /// One-line text a person would type into an ordinary text box:
    /// "3/4", "2 1/3", "x^2", "sqrt(5)", "(x+1)/(x-2)".
    static func linearText(_ list: TeXList) -> String {
        var out = ""
        var index = 0
        while index < list.count {
            let piece = list[index]
            switch piece {
            case .symbol(let s):
                out += s
            case .text(let s):
                out += s
            case .function(let name):
                out += name
            case .fraction(let a, let b):
                let top = linearText(a), bottom = linearText(b)
                if isMixedNumberFraction(list, at: index) {
                    out += " " + top + "/" + bottom
                } else {
                    out += wrapped(top) + "/" + wrapped(bottom)
                }
            case .squareRoot(let a):
                out += "sqrt(" + linearText(a) + ")"
            case .root(let n, let a):
                out += "nthroot(" + linearText(n) + ", " + linearText(a) + ")"
            case .superscript(let a):
                out += a == [.symbol("°")] ? "°" : "^" + wrapped(linearText(a))
            case .subscriptText(let a):
                out += "_" + linearText(a)
            case .group(let a):
                out += linearText(a)
            }
            index += 1
        }
        return out
    }

    private static func wrapped(_ text: String) -> String {
        let simple = text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." }
            || (text.hasPrefix("-") && text.dropFirst().allSatisfy { $0.isNumber || $0 == "." } && text.count > 1)
        return simple ? text : "(" + text + ")"
    }

    /// Calculator syntax for MathExpr: "\frac{3}{4}" → "((3)/(4))",
    /// "2\frac{1}{3}" (a mixed number) → "(2+(1)/(3))", "x^{2}" → "x^(2)".
    /// Returns nil for things the calculator can't work with (±, words, sets).
    static func calculatorText(_ list: TeXList) -> String? {
        var out = ""
        var index = 0
        while index < list.count {
            let piece = list[index]
            switch piece {
            case .symbol(let s):
                switch s {
                case "·", "×": out += "*"
                case "÷": out += "/"
                case "π": out += "pi"
                case "°": break
                case "≤": out += "<="
                case "≥": out += ">="
                case "≠": out += "!="
                case "−": out += "-"
                case "{": out += "("
                case "}": out += ")"
                case "±", "∓", "∞", "∪", "∩", "∅", "∈", "ℝ", "…", "≈", "∠", "△", "%", "⟨", "⟩", "∴", "~", "≅", "∥", "⊥":
                    return nil
                default: out += s
                }
            case .text(let s):
                let trimmed = s.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { break }
                if trimmed == "or" || trimmed == "and" { out += ","; break }
                return nil  // units or words
            case .function(let name):
                out += " " + name
            case .fraction(let a, let b):
                guard let top = calculatorText(a), let bottom = calculatorText(b) else { return nil }
                if isMixedNumberFraction(list, at: index), let whole = trailingInteger(of: out) {
                    // Replace the whole number we already wrote with (whole + top/bottom).
                    out.removeLast(whole.count)
                    out += "(" + whole + "+(" + top + ")/(" + bottom + "))"
                } else {
                    out += "((" + top + ")/(" + bottom + "))"
                }
            case .squareRoot(let a):
                guard let inside = calculatorText(a) else { return nil }
                out += " sqrt(" + inside + ")"
            case .root(let n, let a):
                guard let index = calculatorText(n), let inside = calculatorText(a) else { return nil }
                out += " nthroot(" + index + "," + inside + ")"
            case .superscript(let a):
                if a == [.symbol("°")] || a == [.symbol("\\circ")] { break }  // degrees
                guard let power = calculatorText(a) else { return nil }
                out += "^(" + power + ")"
            case .subscriptText(let a):
                out += "_" + plainText(a)
            case .group(let a):
                guard let inside = calculatorText(a) else { return nil }
                out += "(" + inside + ")"
            }
            index += 1
        }
        return out
    }

    /// A fraction right after a whole number, like 2\frac{1}{3}, is a mixed
    /// number (2 + 1/3), not 2 times 1/3. Only when both parts are plain
    /// numbers and the whole number stands alone (start, or after an operator).
    static func isMixedNumberFraction(_ list: TeXList, at index: Int) -> Bool {
        guard case .fraction(let a, let b) = list[index], isInteger(a), isInteger(b), index > 0 else { return false }
        var j = index - 1
        var sawDigit = false
        while j >= 0, case .symbol(let s) = list[j], s.count == 1, s.first!.isNumber {
            sawDigit = true
            j -= 1
        }
        guard sawDigit else { return false }
        if j < 0 { return true }
        if case .symbol(let s) = list[j] {
            return ["+", "-", "=", "(", ",", "≤", "≥", "<", ">", "[", "±"].contains(s)
        }
        if case .text = list[j] { return true }
        return false
    }

    private static func isInteger(_ list: TeXList) -> Bool {
        !list.isEmpty && list.allSatisfy { if case .symbol(let s) = $0 { return s.allSatisfy(\.isNumber) } else { return false } }
    }

    private static func trailingInteger(of text: String) -> String? {
        let digits = text.reversed().prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits.reversed())
    }

    /// A rough "same characters" form for comparing two answers that the
    /// calculator can't evaluate (like "x \le 5 \text{ or } x > 7").
    static func normalized(_ source: String) -> String {
        plainText(parse(source))
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "·", with: "*")
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "−", with: "-")
    }
}
