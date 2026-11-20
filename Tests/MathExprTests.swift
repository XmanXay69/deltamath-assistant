import Foundation
import Testing

/// Works out `text` with the calculator, or fails the test.
func value(_ text: String, _ values: [String: Double] = [:], angle: AngleUnit = .radians) throws -> Double {
    try Calculator.evaluate(Calculator.parse(text), values, angle: angle)
}

struct MathExprTests {
    @Test func basicArithmetic() throws {
        #expect(try value("3 + 4 * 2") == 11)
        #expect(try value("(3 + 4) * 2") == 14)
        #expect(try value("10 / 4") == 2.5)
        #expect(try value("2^3^2") == 512)          // powers go right to left
        #expect(try value("-2^2") == -4)            // the minus applies after the power
        #expect(try value("(-2)^2") == 4)
        #expect(try value("2^-1") == 0.5)
        #expect(try value("5!") == 120)
        #expect(try value(".5 + 1.25") == 1.75)
    }

    @Test func leftOutMultiplication() throws {
        #expect(try value("2x", ["x": 3]) == 6)
        #expect(try value("3(x+1)", ["x": 2]) == 9)
        #expect(try value("(x+1)(x-1)", ["x": 3]) == 8)
        #expect(try value("2x^2", ["x": 3]) == 18)  // 2·(x²), not (2x)²
        #expect(try value("xy", ["x": 2, "y": 5]) == 10)
        #expect(try value("1/2x", ["x": 4]) == 2)   // (1/2)·x, like a calculator
        #expect(abs(try value("2pi") - 2 * Double.pi) < 1e-12)
    }

    @Test func unicodeSymbols() throws {
        #expect(try value("−3 × 4") == -12)
        #expect(try value("12 ÷ 3") == 4)
        #expect(try value("x²", ["x": 5]) == 25)
        #expect(try value("√16") == 4)
        #expect(abs(try value("π") - Double.pi) < 1e-12)
    }

    @Test func functions() throws {
        #expect(try value("sqrt(50)") == 50.squareRoot())
        #expect(try value("nthroot(3, -8)") == -2)
        #expect(try value("abs(-7)") == 7)
        #expect(try value("|3 - 10|") == 7)
        #expect(abs(try value("sin(30)", angle: .degrees) - 0.5) < 1e-12)
        #expect(abs(try value("cos(pi)") + 1) < 1e-12)
        #expect(try value("log(1000)") == 3)
        #expect(abs(try value("log_2(8)") - 3) < 1e-12)
        #expect(abs(try value("ln(e)") - 1) < 1e-12)
        #expect(abs(try value("asin(0.5)", angle: .degrees) - 30) < 1e-9)
        #expect(try value("(-8)^(1/3)") == -2)
    }

    @Test func undefinedValuesAreErrors() {
        #expect(throws: MathError.self) { try value("1/0") }
        #expect(throws: MathError.self) { try value("sqrt(-4)") }
        #expect(throws: MathError.self) { try value("x + 1") }  // no value for x
        #expect(throws: MathError.self) { try value("3 +") }
    }

    @Test func statements() throws {
        let equation = try Calculator.parseStatement("3x + 5 = 20")
        #expect(try Calculator.holds(equation, ["x": 5]))
        #expect(!(try Calculator.holds(equation, ["x": 4])))

        let chain = try Calculator.parseStatement("-1 < x <= 3")
        #expect(chain.relations == [.less, .lessOrEqual])
        #expect(try Calculator.holds(chain, ["x": 3]))
        #expect(!(try Calculator.holds(chain, ["x": -1])))

        let notEqual = try Calculator.parseStatement("x ≠ 2")
        #expect(try Calculator.holds(notEqual, ["x": 3]))

        // 0.1 + 0.2 isn't exactly 0.3 inside a computer, but it counts as equal.
        #expect(try Calculator.holds(Calculator.parseStatement("0.1 + 0.2 = 0.3"), [:]))
    }

    @Test func lists() throws {
        #expect(try Calculator.evaluateItems(Calculator.parse("(2, -3)")) == [2, -3])
        #expect(try Calculator.evaluateItems(Calculator.parse("2, -3")) == [2, -3])
    }

    @Test func equivalentExpressions() throws {
        func same(_ a: String, _ b: String) throws -> Bool? {
            Calculator.equivalent(try Calculator.parse(a), try Calculator.parse(b))
        }
        #expect(try same("(x+2)(x-3)", "x^2 - x - 6") == true)
        #expect(try same("(x+2)(x-3)", "x^2 + x - 6") == false)
        #expect(try same("2(a+b)", "2a + 2b") == true)
        #expect(try same("sqrt(x^2)", "abs(x)") == true)
        #expect(try same("x^2/x", "x") == true)
        #expect(try same("sqrt(50)", "5sqrt(2)") == true)
    }
}
