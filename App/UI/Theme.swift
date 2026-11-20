//
//  Theme.swift
//  DeltaMath Assistant's look, the same as Window Watcher and AutoWriter:
//  dark gray background, slightly lighter rounded "cards", small gray
//  captions, one accent color (your macOS accent color) and a status "pill".
//
//  The colors are Window Watcher's theme.py values. Unlike AutoWriter (always
//  dark), this app also has Window Watcher's light set, because Settings →
//  Appearance lets you pick Light or Match System. Dark is the default.
//

import AppKit
import SwiftUI

enum Theme {
    static let background = adaptive(dark: 0x1C1C1E, light: 0xF5F5F7)
    static let card = adaptive(dark: 0x262628, light: 0xFFFFFF)
    static let raised = adaptive(dark: 0x2E2E31, light: 0xF2F2F4)
    static let field = adaptive(dark: 0x1C1C1E, light: 0xF2F2F4)
    static let button = adaptive(dark: 0x3A3A3C, light: 0xE9E9ED)
    static let buttonHover = adaptive(dark: 0x48484A, light: 0xDEDEE3)
    static let text = adaptive(dark: 0xF5F5F7, light: 0x1D1D1F)
    static let secondary = adaptive(dark: 0x98989D, light: 0x6E6E73)
    static let red = adaptive(dark: 0xFF453A, light: 0xD70015)
    static let green = adaptive(dark: 0x32D74B, light: 0x248A3D)
    static let orange = adaptive(dark: 0xFF9F0A, light: 0xC93400)
    static let border = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.08)
    })
    static let accent = Color.accentColor
    static let accentSoft = Color.accentColor.opacity(0.16)

    static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.isDark ? dark : light)
        })
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - Text size (Settings → Appearance)

extension EnvironmentValues {
    @Entry var textScale: CGFloat = 1
}

struct ScaledFont: ViewModifier {
    @Environment(\.textScale) private var scale
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

extension View {
    /// A system font that grows with Settings → Appearance → Text size.
    func scaledFont(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}

// MARK: - Building blocks

/// A rounded panel that groups related things.
struct Card<Content: View>: View {
    var padding = EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16)
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border))
    }
}

/// A small gray heading like "SOLUTION" at the top of a card.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.secondary)
    }
}

/// "●  Watching": accent-tinted while something is happening, gray otherwise.
struct StatusPill: View {
    let text: String
    let active: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(active ? Theme.accent : Theme.secondary)
                .frame(width: 7, height: 7)
            Text(text)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(active ? Theme.accent : Theme.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(active ? Theme.accentSoft : Theme.button, in: Capsule())
        .animation(.smooth(duration: 0.25), value: active)
        .animation(.smooth(duration: 0.25), value: text)
    }
}

/// A small rounded tag, like the topic of a question.
struct Chip: View {
    let text: String
    var tint: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// Buttons in Window Watcher's style.
struct DMButtonStyle: ButtonStyle {
    enum Kind { case normal, primary, link, big, quiet }
    var kind: Kind = .normal

    func makeBody(configuration: Configuration) -> some View {
        DMButton(configuration: configuration, kind: kind)
    }

    private struct DMButton: View {
        let configuration: Configuration
        let kind: Kind
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            label
                .opacity(configuration.isPressed ? 0.8 : 1)
                .scaleEffect(configuration.isPressed && kind == .big ? 0.99 : 1)
                .onHover { hovering = $0 }
                .contentShape(Rectangle())
                .animation(.smooth(duration: 0.15), value: hovering)
        }

        @ViewBuilder private var label: some View {
            switch kind {
            case .normal:
                configuration.label
                    .font(.system(size: 13))
                    .foregroundStyle(isEnabled ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(hovering && isEnabled ? Theme.buttonHover : Theme.button, in: RoundedRectangle(cornerRadius: 8))
            case .quiet:
                configuration.label
                    .font(.system(size: 13))
                    .foregroundStyle(isEnabled ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(hovering && isEnabled ? Theme.button : .clear, in: RoundedRectangle(cornerRadius: 7))
            case .primary:
                configuration.label
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.5))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(Theme.accent.opacity(isEnabled ? (hovering ? 0.88 : 1) : 0.35), in: RoundedRectangle(cornerRadius: 8))
            case .big:
                configuration.label
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.5))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(Theme.accent.opacity(isEnabled ? (hovering ? 0.88 : 1) : 0.35), in: RoundedRectangle(cornerRadius: 10))
            case .link:
                configuration.label
                    .font(.system(size: 12))
                    .foregroundStyle(hovering && isEnabled ? Theme.accent : Theme.secondary)
            }
        }
    }
}

extension ButtonStyle where Self == DMButtonStyle {
    static var dm: DMButtonStyle { DMButtonStyle() }
    static var dmPrimary: DMButtonStyle { DMButtonStyle(kind: .primary) }
    static var dmBig: DMButtonStyle { DMButtonStyle(kind: .big) }
    static var dmLink: DMButtonStyle { DMButtonStyle(kind: .link) }
    static var dmQuiet: DMButtonStyle { DMButtonStyle(kind: .quiet) }
}

/// Three bars that fill up with confidence, plus its name.
struct ConfidenceMeter: View {
    let confidence: Confidence

    private var filled: Int {
        switch confidence {
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    var tint: Color {
        switch confidence {
        case .low: return Theme.red
        case .medium: return Theme.orange
        case .high: return Theme.green
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(index < filled ? tint : Theme.button)
                        .frame(width: 5, height: CGFloat(6 + index * 3))
                }
            }
            .frame(height: 12, alignment: .bottom)
            Text("\(confidence.label) confidence")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }
}
