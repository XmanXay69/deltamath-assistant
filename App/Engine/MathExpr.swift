//
//  MathExpr.swift
//  A small calculator: reads math written like "3x + 5 = 20", "sqrt(50)" or
//  "(x+1)(x-2)" and works out its value.
//
//  Claude writes its "checks" (claims like "x = 5 makes 3x + 5 = 20 true") in
//  this calculator syntax, and the app works them out by itself, so a slip in
//  Claude's arithmetic gets caught instead of shown to you as an answer.
//
//  What it understands:
//    numbers         3, -2, 0.75, .5
//    operators       + - * / ^  (also − × · ÷ and ² ³), and 5! (factorial)
//    multiplication  can be left out: 2x, 3(x+1), (x+1)(x-1), 2pi
//    functions       sqrt cbrt nthroot(n, x) abs sin cos tan sec csc cot
//                    asin acos atan ln log (base 10) log_2(x) exp floor ceil
//    constants       pi (or π), e
//    variables       single letters (xy means x times y), or x_1 style names
//    lists           (2, 3) or [1, 4]  (points, intervals, several answers)
//    statements      a = b, a < b, a <= b, a > b, a >= b, a != b (and ≤ ≥ ≠),
//                    also chains like 1 < x <= 5
//

import Foundation

/// A parsed math expression.
nonisolated indirect enum Expr: Equatable, Sendable {
    case number(Double)
    case variable(String)
    case negate(Expr)
    case add(Expr, Expr)
    case subtract(Expr, Expr)
    case multiply(Expr, Expr)
    case divide(Expr, Expr)
    case power(Expr, Expr)
    case factorial(Expr)
    case function(String, [Expr])
    case list([Expr])

    /// Every variable name used in the expression.
    var variables: Set<String> {
        switch self {
        case .number: return []
        case .variable(let name): return [name]
        case .negate(let a), .factorial(let a): return a.variables
        case .add(let a, let b), .subtract(let a, let b), .multiply(let a, let b),
             .divide(let a, let b), .power(let a, let b):
            return a.variables.union(b.variables)
        case .function(_, let args), .list(let args):
            return args.reduce(into: Set<String>()) { $0.formUnion($1.variables) }
        }
    }
}

/// Degrees or radians for sin, cos and tan.
nonisolated enum AngleUnit: String, Codable, Sendable {
    case degrees, radians
}

nonisolated enum MathError: Error, Equatable, Sendable {
    case syntax(String)
    case unknownVariable(String)
    case undefined(String)   // like dividing by zero or the square root of a negative number

    var message: String {
        switch self {
        case .syntax(let text): return "Couldn't read: \(text)"
        case .unknownVariable(let name): return "No value for \(name)"
        case .undefined(let text): return "Undefined: \(text)"
        }
    }
}

/// One comparison in a statement, like "<=".
nonisolated enum Relation: String, Codable, Sendable, CaseIterable {
    case equal = "="
    case notEqual = "!="
    case less = "<"
    case lessOrEqual = "<="
    case greater = ">"
    case greaterOrEqual = ">="

    /// Whether `a relation b` is true, treating numbers this close as equal.
    func holds(_ a: Double, _ b: Double) -> Bool {
        let same = Calculator.nearlyEqual(a, b)
        switch self {
        case .equal: return same
        case .notEqual: return !same
        case .less: return a < b && !same
        case .lessOrEqual: return a < b || same
        case .greater: return a > b && !same
        case .greaterOrEqual: return a > b || same
        }
    }
}

/// "3x + 5 = 20" or "1 < x <= 5": expressions joined by relations.
nonisolated struct Statement: Equatable, Sendable {
    var parts: [Expr]
    var relations: [Relation]   // one fewer than parts
}

nonisolated enum Calculator {

    // MARK: - Reading

    static func parse(_ text: String) throws -> Expr {
        var parser = Parser(tokens: try tokenize(text), source: text)
        let expr = try parser.parseList()
        guard parser.atEnd else { throw MathError.syntax(text) }
        return expr
    }

    /// Reads a statement like "x^2 - 4 = 0" or "-1 < x < 3". A plain
    /// expression (no relation) comes back as a one-part statement.
    static func parseStatement(_ text: String) throws -> Statement {
        var parser = Parser(tokens: try tokenize(text), source: text)
        var parts = [try parser.parseList()]
        var relations: [Relation] = []
        while case .relation(let relation)? = parser.peek {
            parser.advance()
            relations.append(relation)
            parts.append(try parser.parseList())
        }
        guard parser.atEnd else { throw MathError.syntax(text) }
        return Statement(parts: parts, relations: relations)
    }

    // MARK: - Working out values

    static func evaluate(_ expr: Expr, _ values: [String: Double] = [:], angle: AngleUnit = .radians) throws -> Double {
        switch expr {
        case .number(let value):
            return value
        case .variable(let name):
            if let value = values[name] { return value }
            switch name {
            case "pi": return Double.pi
            case "e": return M_E
            default: throw MathError.unknownVariable(name)
            }
        case .negate(let a):
            return -(try evaluate(a, values, angle: angle))
        case .add(let a, let b):
            return try checked(evaluate(a, values, angle: angle) + evaluate(b, values, angle: angle), "a sum")
        case .subtract(let a, let b):
            return try checked(evaluate(a, values, angle: angle) - evaluate(b, values, angle: angle), "a difference")
        case .multiply(let a, let b):
            return try checked(evaluate(a, values, angle: angle) * evaluate(b, values, angle: angle), "a product")
        case .divide(let a, let b):
            let bottom = try evaluate(b, values, angle: angle)
            if bottom == 0 { throw MathError.undefined("division by zero") }
            return try checked(evaluate(a, values, angle: angle) / bottom, "a quotient")
        case .power(let a, let b):
            return try power(evaluate(a, values, angle: angle), evaluate(b, values, angle: angle), exponent: b)
        case .factorial(let a):
            let n = try evaluate(a, values, angle: angle)
            guard n >= 0, n == n.rounded(), n <= 170 else { throw MathError.undefined("\(n)!") }
            return (1...max(Int(n), 1)).reduce(1.0) { $0 * Double($1) }
        case .function(let name, let args):
            let numbers = try args.map { try evaluate($0, values, angle: angle) }
            return try apply(name, numbers, angle: angle)
        case .list:
            throw MathError.syntax("a list can't be one number")
        }
    }

    /// The value of each item, for lists like (2, 3); one item for a plain expression.
    static func evaluateItems(_ expr: Expr, _ values: [String: Double] = [:], angle: AngleUnit = .radians) throws -> [Double] {
        if case .list(let items) = expr {
            return try items.map { try evaluate($0, values, angle: angle) }
        }
        return [try evaluate(expr, values, angle: angle)]
    }

    /// Whether every relation in the statement is true for these values.
    static func holds(_ statement: Statement, _ values: [String: Double], angle: AngleUnit = .radians) throws -> Bool {
        let numbers = try statement.parts.map { try evaluate($0, values, angle: angle) }
        for (index, relation) in statement.relations.enumerated() where !relation.holds(numbers[index], numbers[index + 1]) {
            return false
        }
        return true
    }

    /// Numbers this close count as equal (rounding inside the computer
    /// makes 0.1 + 0.2 come out as 0.30000000000000004).
    static func nearlyEqual(_ a: Double, _ b: Double, relative: Double = 1e-9) -> Bool {
        if a == b { return true }
        let scale = max(1, abs(a), abs(b))
        return abs(a - b) <= relative * scale
    }

    /// Whether two expressions are the same function: equal at several
    /// random values of their variables (like checking that a factored form
    /// matches the original). Values where either side is undefined are skipped.
    static func equivalent(_ a: Expr, _ b: Expr, angle: AngleUnit = .radians, samples: Int = 8) -> Bool? {
        let names = a.variables.union(b.variables).subtracting(["pi", "e"]).sorted()
        var generator = SeededRandom(seed: 20261120)
        var compared = 0
        for attempt in 0..<(samples * 4) {
            var values: [String: Double] = [:]
            for name in names {
                // Mostly small "nice" values, sometimes fractions, never exactly 0 or 1 on the first tries.
                let raw = Double(generator.next() % 6000) / 1000 - 3   // -3.000 ... 2.999
                values[name] = attempt < samples ? raw + 0.37 : raw
            }
            guard let left = try? evaluateItems(a, values, angle: angle),
                  let right = try? evaluateItems(b, values, angle: angle) else { continue }
            guard left.count == right.count else { return false }
            for (x, y) in zip(left, right) where !nearlyEqual(x, y, relative: 1e-7) {
                return false
            }
            compared += 1
            if compared >= samples || names.isEmpty { return true }
        }
        return compared > 0 ? true : nil  // nil: never defined on both sides, can't tell
    }

    // MARK: - Helpers

    private static func checked(_ value: Double, _ what: String) throws -> Double {
        guard value.isFinite else { throw MathError.undefined(what) }
        return value
    }

    private static func power(_ base: Double, _ exponent: Double, exponent expr: Expr) throws -> Double {
        if base < 0 && exponent != exponent.rounded() {
            // (-8)^(1/3) is -2 when the exponent is a fraction with an odd bottom.
            if case .divide(let top, let bottom) = expr,
               let n = try? evaluate(top), let d = try? evaluate(bottom),
               n == n.rounded(), d == d.rounded(), Int(d) % 2 != 0 {
                let root = -pow(-base, 1 / d)
                return try checked(pow(root, n), "a power")
            }
            throw MathError.undefined("an even root of a negative number")
        }
        if base == 0 && exponent < 0 { throw MathError.undefined("division by zero") }
        return try checked(pow(base, exponent), "a power")
    }

    private static func apply(_ name: String, _ args: [Double], angle: AngleUnit) throws -> Double {
        func one() throws -> Double {
            guard args.count == 1 else { throw MathError.syntax("\(name) needs one value") }
            return args[0]
        }
        let toRadians = angle == .degrees ? Double.pi / 180 : 1
        switch name {
        case "sqrt":
            let x = try one()
            guard x >= 0 else { throw MathError.undefined("the square root of a negative number") }
            return x.squareRoot()
        case "cbrt": return cbrt(try one())
        case "nthroot", "root":
            guard args.count == 2 else { throw MathError.syntax("nthroot needs (n, x)") }
            let n = args[0], x = args[1]
            if x < 0 {
                guard n == n.rounded(), Int(n) % 2 != 0 else { throw MathError.undefined("an even root of a negative number") }
                return -pow(-x, 1 / n)
            }
            return pow(x, 1 / n)
        case "abs": return abs(try one())
        case "sin": return sin(try one() * toRadians)
        case "cos": return cos(try one() * toRadians)
        case "tan":
            let x = try one() * toRadians
            guard abs(cos(x)) > 1e-12 else { throw MathError.undefined("tan at 90°") }
            return tan(x)
        case "sec": return try checked(1 / cos(try one() * toRadians), "sec")
        case "csc": return try checked(1 / sin(try one() * toRadians), "csc")
        case "cot": return try checked(1 / tan(try one() * toRadians), "cot")
        case "asin", "arcsin":
            let x = try one()
            guard abs(x) <= 1 else { throw MathError.undefined("asin") }
            return asin(x) / toRadians
        case "acos", "arccos":
            let x = try one()
            guard abs(x) <= 1 else { throw MathError.undefined("acos") }
            return acos(x) / toRadians
        case "atan", "arctan": return atan(try one()) / toRadians
        case "ln":
            let x = try one()
            guard x > 0 else { throw MathError.undefined("ln") }
            return log(x)
        case "log":
            let x = try one()
            guard x > 0 else { throw MathError.undefined("log") }
            return log10(x)
        case "exp": return try checked(exp(try one()), "exp")
        case "floor": return floor(try one())
        case "ceil": return ceil(try one())
        default:
            if name.hasPrefix("log_"), let base = Double(name.dropFirst(4)) {
                let x = try one()
                guard x > 0, base > 0, base != 1 else { throw MathError.undefined("log") }
                return log(x) / log(base)
            }
            throw MathError.syntax("unknown function \(name)")
        }
    }

    // MARK: - Turning text into tokens

    nonisolated enum Token: Equatable, Sendable {
        case number(Double)
        case name(String)
        case op(Character)        // + - * / ^ !
        case open(Character)      // ( [
        case close(Character)     // ) ]
        case bar                  // |
        case comma
        case relation(Relation)
    }

    static let functions: Set<String> = [
        "sqrt", "cbrt", "nthroot", "root", "abs", "sin", "cos", "tan", "sec", "csc", "cot",
        "asin", "acos", "atan", "arcsin", "arccos", "arctan", "ln", "log", "exp", "floor", "ceil",
    ]

    static func tokenize(_ text: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        func peek(_ offset: Int = 1) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case " ", "\t", "\n", "\u{00A0}", "$":
                i += 1
            case "0"..."9", ".":
                var j = i
                var seenDot = false
                while j < chars.count, chars[j].isASCII, chars[j].isNumber || (chars[j] == "." && !seenDot) {
                    if chars[j] == "." { seenDot = true }
                    j += 1
                }
                // Thousands separators like 1,234 are not supported on purpose:
                // "1,234" is read as the list (1, 234).
                guard let value = Double(String(chars[i..<j])) else { throw MathError.syntax(text) }
                tokens.append(.number(value))
                i = j
            case "+", "*", "/", "^", "!":
                if c == "!" && peek() == "=" {
                    tokens.append(.relation(.notEqual)); i += 2
                } else if c == "*" && peek() == "*" {
                    tokens.append(.op("^")); i += 2   // 2**3
                } else {
                    tokens.append(.op(c)); i += 1
                }
            case "-", "\u{2212}", "\u{2013}":
                tokens.append(.op("-")); i += 1
            case "\u{00D7}", "\u{00B7}", "\u{22C5}":
                tokens.append(.op("*")); i += 1
            case "\u{00F7}":
                tokens.append(.op("/")); i += 1
            case "\u{00B2}":
                tokens += [.op("^"), .number(2)]; i += 1
            case "\u{00B3}":
                tokens += [.op("^"), .number(3)]; i += 1
            case "\u{221A}":
                tokens.append(.name("sqrt")); i += 1
            case "\u{03C0}":
                tokens.append(.name("pi")); i += 1
            case "(", "[", "{":
                tokens.append(.open(c == "{" ? "(" : c)); i += 1
            case ")", "]", "}":
                tokens.append(.close(c == "}" ? ")" : c)); i += 1
            case "|":
                tokens.append(.bar); i += 1
            case ",", ";":
                tokens.append(.comma); i += 1
            case "=":
                tokens.append(.relation(.equal)); i += peek() == "=" ? 2 : 1
            case "<":
                if peek() == "=" { tokens.append(.relation(.lessOrEqual)); i += 2 }
                else { tokens.append(.relation(.less)); i += 1 }
            case ">":
                if peek() == "=" { tokens.append(.relation(.greaterOrEqual)); i += 2 }
                else { tokens.append(.relation(.greater)); i += 1 }
            case "\u{2264}": tokens.append(.relation(.lessOrEqual)); i += 1
            case "\u{2265}": tokens.append(.relation(.greaterOrEqual)); i += 1
            case "\u{2260}": tokens.append(.relation(.notEqual)); i += 1
            case "\u{00B0}":
                i += 1  // degrees: the angle unit says how to read it
            default:
                guard c.isLetter else { throw MathError.syntax(text) }
                var j = i
                while j < chars.count, chars[j].isLetter, chars[j].isASCII { j += 1 }
                if j == i { j = i + 1 }  // a single non-ASCII letter like θ
                var word = String(chars[i..<j]).lowercased() == "pi" ? "pi" : String(chars[i..<j])
                i = j
                // log_2 or x_1
                if i < chars.count, chars[i] == "_" {
                    var k = i + 1
                    if k < chars.count, chars[k] == "{" { k += 1 }
                    var sub = ""
                    while k < chars.count, chars[k].isLetter || chars[k].isNumber || chars[k] == "." { sub.append(chars[k]); k += 1 }
                    if k < chars.count, chars[k] == "}" { k += 1 }
                    if !sub.isEmpty {
                        word += "_" + sub
                        i = k
                    }
                }
                tokens += splitWord(word)
            }
        }
        return tokens
    }

    /// "sqrt" stays one name, "pi" too, but "xy" is x times y and "2ab" is 2·a·b.
    private static func splitWord(_ word: String) -> [Token] {
        if functions.contains(word.lowercased()) || word.lowercased().hasPrefix("log_") {
            return [.name(word.lowercased())]
        }
        if word == "pi" || word.contains("_") || word.count == 1 {
            return [.name(word)]
        }
        // A function name glued to a variable, like "sinx" or "pix": peel it off the front.
        for name in functions.sorted(by: { $0.count > $1.count }) where word.lowercased().hasPrefix(name) {
            return [.name(name)] + splitWord(String(word.dropFirst(name.count)))
        }
        if word.lowercased().hasPrefix("pi") {
            return [.name("pi")] + splitWord(String(word.dropFirst(2)))
        }
        return word.map { .name(String($0)) }
    }

    // MARK: - Turning tokens into an expression

    nonisolated struct Parser {
        let tokens: [Token]
        let source: String
        var index = 0

        var atEnd: Bool { index >= tokens.count }
        var peek: Token? { index < tokens.count ? tokens[index] : nil }
        mutating func advance() { index += 1 }

        /// A list "2, 3" (without brackets) or a single expression.
        mutating func parseList() throws -> Expr {
            let first = try parseSum()
            guard peek == .comma else { return first }
            var items = [first]
            while peek == .comma {
                advance()
                items.append(try parseSum())
            }
            return .list(items)
        }

        mutating func parseSum() throws -> Expr {
            var left = try parseProduct()
            while case .op(let c)? = peek, c == "+" || c == "-" {
                advance()
                let right = try parseProduct()
                left = c == "+" ? .add(left, right) : .subtract(left, right)
            }
            return left
        }

        mutating func parseProduct() throws -> Expr {
            var left = try parseUnary()
            while true {
                if case .op(let c)? = peek, c == "*" || c == "/" {
                    advance()
                    let right = try parseUnary()
                    left = c == "*" ? .multiply(left, right) : .divide(left, right)
                } else if startsFactor {
                    // Left-out multiplication: 2x, 3(x+1), x sqrt(2)
                    let right = try parsePower()
                    left = .multiply(left, right)
                } else {
                    return left
                }
            }
        }

        /// Whether the next token can start a factor that's multiplied without a "*".
        var startsFactor: Bool {
            switch peek {
            case .number?, .name?, .open?: return true
            default: return false
            }
        }

        mutating func parseUnary() throws -> Expr {
            if case .op(let c)? = peek, c == "-" || c == "+" {
                advance()
                let operand = try parseUnary()
                return c == "-" ? .negate(operand) : operand
            }
            return try parsePower()
        }

        /// Powers go right to left (2^3^2 is 2^9), and -2^2 is -(2^2).
        mutating func parsePower() throws -> Expr {
            let base = try parsePostfix()
            if case .op("^")? = peek {
                advance()
                let exponent = try parseUnary()
                return .power(base, exponent)
            }
            return base
        }

        mutating func parsePostfix() throws -> Expr {
            var value = try parsePrimary()
            while case .op("!")? = peek {
                advance()
                value = .factorial(value)
            }
            return value
        }

        mutating func parsePrimary() throws -> Expr {
            guard let token = peek else { throw MathError.syntax(source) }
            advance()
            switch token {
            case .number(let value):
                return .number(value)
            case .name(let name):
                if Calculator.functions.contains(name) || name.hasPrefix("log_") {
                    // sqrt(2), sqrt 2, nthroot(3, 8), sin^2(x) is not supported
                    if case .open? = peek {
                        advance()
                        var args = [try parseSum()]
                        while peek == .comma {
                            advance()
                            args.append(try parseSum())
                        }
                        guard case .close? = peek else { throw MathError.syntax(source) }
                        advance()
                        return .function(name, args)
                    }
                    return .function(name, [try parsePower()])
                }
                return .variable(name)
            case .open:
                let inside = try parseList()
                guard case .close? = peek else { throw MathError.syntax(source) }
                advance()
                return inside
            case .bar:
                let inside = try parseSum()
                guard peek == .bar else { throw MathError.syntax(source) }
                advance()
                return .function("abs", [inside])
            default:
                throw MathError.syntax(source)
            }
        }
    }
}

/// A tiny repeatable random number generator, so checks give the same result every run.
nonisolated struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
