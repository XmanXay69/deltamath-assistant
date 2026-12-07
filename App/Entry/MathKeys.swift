//
//  MathKeys.swift
//  Which keys to press to put an answer into a DeltaMath answer box.
//
//  DeltaMath's math boxes aren't ordinary text boxes. They're math editors:
//    - "^" starts an exponent, and you press → to leave it again (and with
//      DeltaMath's default settings, typing + or − also jumps out of it, so a
//      "binomial exponent" like x^(n+1) needs parentheses),
//    - "/" turns what's before the cursor into the top of a fraction,
//    - "(" adds the ")" for you, and typing ")" steps past it,
//    - a backslash starts a command: \frac, \sqrt, \le, \pi... finished with the
//      Space KEY. (A typed space character would also land in the box, as "\ ".
//      Tested with MathQuill, the editor DeltaMath's boxes behave like: the
//      Space key finishes the command and adds nothing.)
//  Typing "x^2+1" letter by letter would put "+1" in the wrong place, so this
//  file turns the answer (in LaTeX) into the exact key presses that build it.
//
//  Three ways to type, tried in this order when needed:
//    mathCommands  a math box, using the \frac and \sqrt commands (the most exact)
//    mathBasic     a math box, using only / ^ ( and typed names, for boxes
//                  where commands don't work; mixed numbers become 2+1/3
//    plainText     an ordinary text box: one line like "3/4" or "x^2"
//

import Foundation

/// One step of typing into a box.
nonisolated enum EntryKey: Equatable, Sendable {
    case text(String)       // characters, typed one at a time
    case space              // the Space key itself: finishes a \command
    case right              // → (leave an exponent, fraction part or root)
    case left
    case backspace
    case tab
}

nonisolated enum EntryStyle: String, Codable, Sendable, CaseIterable {
    case mathCommands, mathBasic, plainText

    var name: String {
        switch self {
        case .mathCommands: return "math box"
        case .mathBasic: return "math box (simple keys)"
        case .plainText: return "text box"
        }
    }
}

nonisolated enum MathKeys {

    /// The answers of a list like "-1, \frac{7}{4}", split at its top-level commas only:
    /// "(2, 3)" and "(-\infty, 4]" stay whole. One piece for anything that isn't a list.
    static func listPieces(_ latex: String) -> [String] {
        var pieces: [String] = [], current = "", depth = 0
        for character in latex {
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth = max(0, depth - 1)
            default: break
            }
            if character == ",", depth == 0 {
                pieces.append(current); current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append(current)
        let trimmed = pieces.map { $0.trimmingCharacters(in: .whitespaces) }
        return trimmed.contains(where: \.isEmpty) ? [latex] : trimmed
    }

    static func keys(forLatex latex: String, style: EntryStyle) -> [EntryKey] {
        let list = Latex.parse(latex)
        if style == .plainText {
            let line = Latex.linearText(list).trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? [] : [.text(line)]
        }
        return merged(keys(for: list, style: style))
    }

    static func keys(for list: TeXList, style: EntryStyle) -> [EntryKey] {
        var out: [EntryKey] = []
        for (index, piece) in list.enumerated() {
            switch piece {
            case .symbol(let s):
                out += symbolKeys(s, style: style)

            case .function(let name):
                out.append(.text(name))  // DeltaMath turns "sin", "log"... into function names by itself

            case .text(let s):
                if s.hasPrefix("\\") {
                    // A command this app doesn't know: let the box try it.
                    if style == .mathCommands { out += command(String(s.dropFirst())) }
                } else if !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    out += style == .mathCommands ? command("text") + [.text(s), .right] : [.text(s)]
                }

            case .group(let inside):
                out += keys(for: inside, style: style)

            case .fraction(let top, let bottom):
                out += fractionKeys(top, bottom, mixed: Latex.isMixedNumberFraction(list, at: index), style: style)

            case .squareRoot(let inside):
                out += style == .mathCommands ? command("sqrt") : [.text("sqrt")]
                out += keys(for: inside, style: style) + [.right]

            case .root(let index, let inside):
                if style == .mathCommands {
                    // \nthroot puts the cursor in the small index first, then → moves under the root.
                    out += command("nthroot") + keys(for: index, style: style) + [.right]
                        + keys(for: inside, style: style) + [.right]
                } else {
                    // x^(1/n): the same value without the root command.
                    out += [.text("(")] + keys(for: inside, style: style) + [.text(")"), .text("^")]
                        + keys(for: [.fraction([.symbol("1")], index)], style: style) + [.right]
                }

            case .superscript(let inside):
                if inside == [.symbol("°")] {
                    out += style == .mathCommands ? command("degree") : [.text("°")]
                } else if needsParentheses(inside) {
                    out += [.text("^"), .text("(")] + keys(for: inside, style: style) + [.text(")"), .right]
                } else {
                    out += [.text("^")] + keys(for: inside, style: style) + [.right]
                }

            case .subscriptText(let inside):
                out += [.text("_")] + keys(for: inside, style: style) + [.right]
            }
        }
        return out
    }

    // MARK: - Pieces

    /// A command like \frac, ended with the Space key. The box then builds
    /// the structure and puts the cursor in its first slot.
    static func command(_ name: String) -> [EntryKey] {
        [.text("\\" + name), .space]
    }

    static func fractionKeys(_ top: TeXList, _ bottom: TeXList, mixed: Bool, style: EntryStyle) -> [EntryKey] {
        switch style {
        case .mathCommands:
            // \frac: cursor in the top; → moves to the bottom; → again leaves the fraction.
            return command("frac") + keys(for: top, style: style) + [.right] + keys(for: bottom, style: style) + [.right]
        case .mathBasic, .plainText:
            // "/" takes the pieces just before it as the top of the fraction.
            var out: [EntryKey] = mixed ? [.text("+")] : []
            if isSimple(top) {
                out += keys(for: top, style: style)
            } else {
                out += [.text("(")] + keys(for: top, style: style) + [.text(")")]
            }
            return out + [.text("/")] + keys(for: bottom, style: style) + [.right]
        }
    }

    static func symbolKeys(_ s: String, style: EntryStyle) -> [EntryKey] {
        let commands: [String: String] = [
            "≤": "le", "≥": "ge", "≠": "ne", "±": "pm", "∓": "mp", "π": "pi", "θ": "theta", "α": "alpha",
            "β": "beta", "∞": "infty", "°": "degree", "∠": "angle", "≈": "approx", "∪": "cup", "∩": "cap",
            "∅": "emptyset", "÷": "div", "△": "triangle", "∥": "parallel", "⊥": "perp", "≅": "cong",
        ]
        if let name = commands[s] {
            if style == .mathCommands { return command(name) }
            // Without commands: type what a person would type.
            let typed: [String: String] = ["≤": "<=", "≥": ">=", "≠": "!=", "π": "pi", "∞": "infinity", "÷": "/", "±": "+-"]
            return [.text(typed[s] ?? s)]
        }
        switch s {
        case "·", "×": return [.text("*")]
        case "−": return [.text("-")]
        case " ": return []
        case "…": return [.text("...")]
        case "ℝ": return [.text("R")]
        default: return [.text(s)]
        }
    }

    /// An exponent like n+1 or 2x-3 needs parentheses: with DeltaMath's
    /// default settings, typing + or − in an exponent jumps out of it. A
    /// minus sign at the very start (x^-2) stays in.
    static func needsParentheses(_ inside: TeXList) -> Bool {
        for (index, piece) in inside.enumerated() where index > 0 {
            if case .symbol(let s) = piece, ["+", "-", "−", "=", "<", ">", "±", "≤", "≥"].contains(s) {
                return true
            }
        }
        return false
    }

    /// Only digits, letters and decimal points (no operators), so "/" takes all of it.
    static func isSimple(_ list: TeXList) -> Bool {
        list.allSatisfy { piece in
            if case .symbol(let s) = piece { return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." } }
            return false
        }
    }

    /// Joins neighbouring text pieces, so the plan reads as "3x+" instead of "3", "x", "+".
    static func merged(_ keys: [EntryKey]) -> [EntryKey] {
        var out: [EntryKey] = []
        for key in keys {
            if case .text(let next) = key, case .text(let previous)? = out.last {
                out[out.count - 1] = .text(previous + next)
            } else {
                out.append(key)
            }
        }
        return out
    }

    /// A short readable version for logs and tests: "\frac ␣3→4→".
    static func describe(_ keys: [EntryKey]) -> String {
        keys.map { key in
            switch key {
            case .text(let s): return s.replacingOccurrences(of: " ", with: "␣")
            case .space: return "␣"
            case .right: return "→"
            case .left: return "←"
            case .backspace: return "⌫"
            case .tab: return "⇥"
            }
        }.joined()
    }
}
