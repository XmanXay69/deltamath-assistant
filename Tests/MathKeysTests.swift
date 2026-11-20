import Foundation
import Testing

/// The key plan for an answer, written short: "\frac␣3→4→".
func plan(_ latex: String, _ style: EntryStyle = .mathCommands) -> String {
    MathKeys.describe(MathKeys.keys(forLatex: latex, style: style))
}

struct MathKeysTests {
    @Test func plainNumbersAndExpressions() {
        #expect(plan("5") == "5")
        #expect(plan("-12.5") == "-12.5")
        #expect(plan("3x+5") == "3x+5")
        #expect(plan("(2,-3)") == "(2,-3)")   // the box adds ")" itself; typing ")" steps past it
        #expect(plan("2, -3") == "2,-3")
    }

    @Test func exponentsAreLeftWithTheArrow() {
        #expect(plan("x^{2}+1") == "x^2→+1")
        #expect(plan("x^2-4x+4") == "x^2→-4x+4")
        #expect(plan("2^{-3}") == "2^-3→")          // a leading minus stays in the exponent
        #expect(plan("x^{n+1}") == "x^(n+1)→")      // binomial exponent: parentheses keep it together
        #expect(plan("e^{2x-1}") == "e^(2x-1)→")
        #expect(plan("x^{\\frac{1}{2}}") == "x^\\frac␣1→2→→")
    }

    @Test func fractionsWithCommands() {
        #expect(plan("\\frac{3}{4}") == "\\frac␣3→4→")
        #expect(plan("-\\frac{3}{4}") == "-\\frac␣3→4→")
        #expect(plan("2\\frac{1}{3}") == "2\\frac␣1→3→")              // mixed number stays mixed
        #expect(plan("\\frac{x+1}{x-2}") == "\\frac␣x+1→x-2→")
        #expect(plan("\\frac{3}{4}x+2") == "\\frac␣3→4→x+2")
    }

    @Test func fractionsWithSimpleKeys() {
        #expect(plan("\\frac{3}{4}", .mathBasic) == "3/4→")
        #expect(plan("\\frac{x+1}{x-2}", .mathBasic) == "(x+1)/x-2→")   // parentheses make "/" take all of x+1
        #expect(plan("2\\frac{1}{3}", .mathBasic) == "2+1/3→")          // same value, without a mixed number
        #expect(plan("-\\frac{3}{4}", .mathBasic) == "-3/4→")
    }

    @Test func rootsAndSymbols() {
        #expect(plan("\\sqrt{5}") == "\\sqrt␣5→")
        #expect(plan("5\\sqrt{2}") == "5\\sqrt␣2→")
        #expect(plan("\\sqrt{x+1}") == "\\sqrt␣x+1→")
        #expect(plan("\\sqrt[3]{8}") == "\\nthroot␣3→8→")
        #expect(plan("\\sqrt{5}", .mathBasic) == "sqrt5→")
        #expect(plan("x\\le 5") == "x\\le␣5")
        #expect(plan("x\\ge -2") == "x\\ge␣-2")
        #expect(plan("x\\le 5", .mathBasic) == "x<=5")
        #expect(plan("3\\pi") == "3\\pi␣")
        #expect(plan("\\pm 3") == "\\pm␣3")
        #expect(plan("2\\cdot 3") == "2*3")
        #expect(plan("45^{\\circ}") == "45\\degree␣")
    }

    @Test func ordinaryTextBoxes() {
        #expect(plan("\\frac{3}{4}", .plainText) == "3/4")
        #expect(plan("2\\frac{1}{3}", .plainText) == "2␣1/3")
        #expect(plan("x^{2}+1", .plainText) == "x^2+1")
        #expect(plan("\\sqrt{5}", .plainText) == "sqrt(5)")
    }

    @Test func nestedStructures() {
        // (x+1)²/2: the exponent is left first, then the fraction.
        #expect(plan("\\frac{\\left(x+1\\right)^{2}}{2}") == "\\frac␣(x+1)^2→→2→")
        // √(x²+1)
        #expect(plan("\\sqrt{x^{2}+1}") == "\\sqrt␣x^2→+1→")
    }
}
