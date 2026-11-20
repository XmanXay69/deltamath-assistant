//
//  MathText.swift
//  Draws a LaTeX answer the way it looks on paper: real fractions, raised
//  exponents, square roots with their bar. Built from plain SwiftUI views
//  (no web view, nothing downloaded), from the tree in Engine/Latex.swift.
//

import SwiftUI

struct MathText: View {
    let list: TeXList
    var size: CGFloat = 20

    init(latex: String, size: CGFloat = 20) {
        self.list = Latex.parse(latex)
        self.size = size
    }

    init(list: TeXList, size: CGFloat) {
        self.list = list
        self.size = size
    }

    var body: some View {
        MathRow(list: list, size: size)
            .fixedSize()
            .accessibilityLabel(Latex.linearText(list))
    }
}

/// One line of math: runs of plain text joined into one Text (so exponents
/// sit on the right baseline), with fractions and roots as their own views.
private struct MathRow: View {
    let list: TeXList
    let size: CGFloat

    private enum Segment {
        case text(Text)
        case view(TeX)
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        var run: Text?
        func flush() {
            if let current = run { result.append(.text(current)) }
            run = nil
        }
        for piece in list {
            if let text = inlineText(piece) {
                run = run.map { $0 + text } ?? text
            } else {
                flush()
                result.append(.view(piece))
            }
        }
        flush()
        return result
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let text):
                    text
                case .view(let piece):
                    MathPiece(piece: piece, size: size)
                }
            }
        }
    }

    /// Text for pieces that can sit inside a line of text, or nil for fractions and roots.
    private func inlineText(_ piece: TeX) -> Text? {
        switch piece {
        case .symbol(let s):
            let shown = s == "-" ? "−" : (s == "*" ? "·" : s)
            let spaced = ["=", "+", "−", "≤", "≥", "<", ">", "≠", "±", "≈"].contains(shown) && size >= 14
            let isVariable = s.count == 1 && s.first!.isLetter && s.first!.isASCII
            return Text(spaced ? " \(shown) " : shown)
                .font(.system(size: size, weight: .regular, design: isVariable ? .serif : .default))
                .italic(isVariable)
        case .function(let name):
            return Text(name).font(.system(size: size))
        case .text(let s):
            return Text(s.hasPrefix("\\") ? String(s.dropFirst()) : s).font(.system(size: size * 0.85))
        case .superscript(let inside) where isFlat(inside):
            return Text(Latex.plainText(inside)).font(.system(size: size * 0.62)).baselineOffset(size * 0.42)
        case .subscriptText(let inside) where isFlat(inside):
            return Text(Latex.plainText(inside)).font(.system(size: size * 0.62)).baselineOffset(-size * 0.18)
        case .group(let inside) where isFlat(inside):
            return inside.compactMap(inlineText).reduce(Text(""), +)
        default:
            return nil
        }
    }

    private func isFlat(_ list: TeXList) -> Bool {
        list.allSatisfy { piece in
            switch piece {
            case .symbol, .function, .text: return true
            default: return false
            }
        }
    }
}

private struct MathPiece: View {
    let piece: TeX
    let size: CGFloat

    var body: some View {
        switch piece {
        case .fraction(let top, let bottom):
            VStack(spacing: size * 0.08) {
                MathRow(list: top, size: size * 0.82)
                Rectangle().frame(height: max(1, size * 0.06))
                MathRow(list: bottom, size: size * 0.82)
            }
            .fixedSize()
            .padding(.horizontal, size * 0.1)
        case .squareRoot(let inside):
            radical(nil, inside)
        case .root(let index, let inside):
            radical(index, inside)
        case .superscript(let inside):
            MathRow(list: inside, size: size * 0.62)
                .padding(.bottom, size * 0.75)
        case .subscriptText(let inside):
            MathRow(list: inside, size: size * 0.62)
                .padding(.top, size * 0.5)
        case .group(let inside):
            MathRow(list: inside, size: size)
        default:
            EmptyView()
        }
    }

    private func radical(_ index: TeXList?, _ inside: TeXList) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            if let index {
                MathRow(list: index, size: size * 0.5)
                    .padding(.bottom, size * 0.55)
                    .padding(.trailing, -size * 0.12)
            }
            Text("√").font(.system(size: size * 1.1, weight: .light))
            MathRow(list: inside, size: size)
                .padding(.top, size * 0.12)
                .padding(.horizontal, size * 0.06)
                .overlay(alignment: .top) {
                    Rectangle().frame(height: max(1, size * 0.06))
                }
        }
        .fixedSize()
    }
}
