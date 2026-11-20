import Foundation
import Testing

/// LaTeX → calculator syntax → value.
func latexValue(_ latex: String, _ values: [String: Double] = [:]) throws -> Double {
    let text = try #require(Latex.calculatorText(Latex.parse(latex)), "calculator text for \(latex)")
    return try Calculator.evaluate(Calculator.parse(text), values)
}

struct LatexTests {
    @Test func readsStructure() {
        #expect(Latex.parse("\\frac{3}{4}") == [.fraction([.symbol("3")], [.symbol("4")])])
        #expect(Latex.parse("x^{2}") == [.symbol("x"), .superscript([.symbol("2")])])
        #expect(Latex.parse("x^2") == [.symbol("x"), .superscript([.symbol("2")])])
        #expect(Latex.parse("\\sqrt{5}") == [.squareRoot([.symbol("5")])])
        #expect(Latex.parse("\\sqrt[3]{8}") == [.root([.symbol("3")], [.symbol("8")])])
        #expect(Latex.parse("\\left(x+1\\right)") == [.symbol("("), .symbol("x"), .symbol("+"), .symbol("1"), .symbol(")")])
        #expect(Latex.parse("x\\le 5") == [.symbol("x"), .symbol("≤"), .symbol("5")])
        #expect(Latex.parse("\\frac12") == [.fraction([.symbol("1")], [.symbol("2")])])
    }

    @Test func values() throws {
        #expect(try latexValue("\\frac{3}{4}") == 0.75)
        #expect(try latexValue("-\\frac{3}{4}") == -0.75)
        #expect(try latexValue("2\\frac{1}{3}") == 2 + 1.0 / 3)   // a mixed number, not 2 × 1/3
        #expect(try latexValue("-2\\frac{1}{2}") == -2.5)
        #expect(try latexValue("3\\cdot\\frac{1}{3}") == 1)       // a product, not a mixed number
        #expect(try latexValue("x\\frac{1}{2}", ["x": 4]) == 2)
        #expect(try latexValue("\\sqrt{50}") == 50.squareRoot())
        #expect(try latexValue("5\\sqrt{2}") == 5 * 2.0.squareRoot())
        #expect(try latexValue("\\sqrt[3]{-27}") == -3)
        #expect(try latexValue("x^{2}-4x+4", ["x": 5]) == 9)
        #expect(try latexValue("2^{-3}") == 0.125)
        #expect(try latexValue("\\frac{x+1}{x-2}", ["x": 3]) == 4)
        #expect(abs(try latexValue("3\\pi") - 3 * Double.pi) < 1e-12)
        #expect(try latexValue("\\left(2\\right)^{3}") == 8)
        #expect(try latexValue("45^{\\circ}") == 45)
        #expect(try latexValue("12.5") == 12.5)
    }

    @Test func thingsTheCalculatorCantDo() {
        #expect(Latex.calculatorText(Latex.parse("\\pm 3")) == nil)
        #expect(Latex.calculatorText(Latex.parse("(-\\infty, 3]")) == nil)
        #expect(Latex.calculatorText(Latex.parse("5\\text{ cm}")) == nil)
    }

    @Test func oneLineText() {
        #expect(Latex.linearText(Latex.parse("\\frac{3}{4}")) == "3/4")
        #expect(Latex.linearText(Latex.parse("2\\frac{1}{3}")) == "2 1/3")
        #expect(Latex.linearText(Latex.parse("\\frac{x+1}{2}")) == "(x+1)/2")
        #expect(Latex.linearText(Latex.parse("x^{2}+1")) == "x^2+1")
        #expect(Latex.linearText(Latex.parse("x^{n+1}")) == "x^(n+1)")
        #expect(Latex.linearText(Latex.parse("\\sqrt{5}")) == "sqrt(5)")
        #expect(Latex.linearText(Latex.parse("-\\frac{3}{4}")) == "-3/4")
        #expect(Latex.linearText(Latex.parse("45^{\\circ}")) == "45°")
    }

    /// DeltaMath's boxes copy their contents as LaTeX like this; it must read back the same.
    @Test func readsWhatAMathBoxCopies() throws {
        #expect(Verifier.latexMatches("\\frac{3}{4}", "0.75"))
        #expect(Verifier.latexMatches("\\left(x+2\\right)\\left(x-3\\right)", "(x-3)(x+2)"))
        #expect(Verifier.latexMatches("x\\le5", "x \\le 5"))
        #expect(Verifier.latexMatches("x^{\\left(n+1\\right)}", "x^{n+1}"))
        #expect(!Verifier.latexMatches("x^2+1", "x^{2+1}"))
        #expect(Verifier.latexMatches("2\\frac{1}{3}", "\\frac{7}{3}"))
        #expect(Verifier.latexMatches("2+\\frac{1}{3}", "2\\frac{1}{3}"))
        #expect(!Verifier.latexMatches("\\frac{21}{3}", "2\\frac{1}{3}"))
        #expect(Verifier.latexMatches("\\left(2,-3\\right)", "(2,-3)"))
    }
}
