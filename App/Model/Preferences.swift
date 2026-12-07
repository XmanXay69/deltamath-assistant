//
//  Preferences.swift
//  Every setting in the Settings window, saved between launches.
//
//  Each one is used somewhere real: the Claude call, the capture loop, the
//  answer typing, the shortcuts or the look. Changing one takes effect right away.
//

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class Preferences: ObservableObject {
    private let defaults: UserDefaults

    // MARK: AI
    /// "opus", "sonnet", "haiku", or "" for whatever Claude Code is set to.
    @Published var model: String { didSet { save(model, "model") } }
    @Published var effort: String { didSet { save(effort, "effort") } }
    /// Solve each question a second time, independently, and compare.
    @Published var secondSolve: Bool { didSet { save(secondSolve, "secondSolve") } }
    /// The model for the second solve ("" = same as the first).
    @Published var secondModel: String { didSet { save(secondModel, "secondModel") } }
    /// When the two disagree or a check fails, ask a third time with both answers.
    @Published var reconcile: Bool { didSet { save(reconcile, "reconcile") } }
    @Published var timeoutSeconds: Double { didSet { save(timeoutSeconds, "timeoutSeconds") } }

    // MARK: Monitoring
    @Published var captureInterval: Double { didSet { save(captureInterval, "captureInterval") } }
    /// Solve new questions by themselves (otherwise only when you press Analyze Now).
    @Published var autoAnalyze: Bool { didSet { save(autoAnalyze, "autoAnalyze") } }
    /// Watch the same window again when the app opens.
    @Published var resumeOnLaunch: Bool { didSet { save(resumeOnLaunch, "resumeOnLaunch") } }
    /// Longest wait for the screen to stop changing before reading it anyway (clocks, animations).
    @Published var maxSettleSeconds: Double { didSet { save(maxSettleSeconds, "maxSettleSeconds") } }

    // MARK: Window Watcher (capture)
    @Published var maxLongEdge: Int { didSet { save(maxLongEdge, "maxLongEdge") } }
    @Published var extraDetail: Bool { didSet { save(extraDetail, "extraDetail") } }
    @Published var changeThreshold: Double { didSet { save(changeThreshold, "changeThreshold") } }
    @Published var pixelTolerance: Int { didSet { save(pixelTolerance, "pixelTolerance") } }

    // MARK: AutoWriter (typing)
    @Published var keyDelayMilliseconds: Double { didSet { save(keyDelayMilliseconds, "keyDelay") } }
    @Published var readBack: Bool { didSet { save(readBack, "readBack") } }
    @Published var autoAdvance: Bool { didSet { save(autoAdvance, "autoAdvance") } }
    @Published var replaceExisting: Bool { didSet { save(replaceExisting, "replaceExisting") } }
    /// Ask before typing an answer that isn't verified.
    @Published var confirmUnverified: Bool { didSet { save(confirmUnverified, "confirmUnverified") } }
    /// Auto mode: type and submit every answer without being asked (and retry one marked wrong). Off until you turn it on.
    @Published var autoMode: Bool { didSet { save(autoMode, "autoMode") } }
    /// The tab in front: DeltaMath or Positive Physics.
    @Published var site: Site { didSet { save(site.rawValue, "site") } }

    // MARK: Shortcuts
    @Published var enterShortcut: HotKeys.Shortcut { didSet { save(enterShortcut, "enterShortcut") } }
    @Published var analyzeShortcut: HotKeys.Shortcut { didSet { save(analyzeShortcut, "analyzeShortcut") } }
    @Published var pauseShortcut: HotKeys.Shortcut { didSet { save(pauseShortcut, "pauseShortcut") } }
    @Published var showShortcut: HotKeys.Shortcut { didSet { save(showShortcut, "showShortcut") } }
    @Published var autoShortcut: HotKeys.Shortcut { didSet { save(autoShortcut, "autoShortcut") } }

    // MARK: Appearance
    @Published var appearance: AppearanceChoice { didSet { save(appearance.rawValue, "appearance"); applyAppearance() } }
    @Published var showPreview: Bool { didSet { save(showPreview, "showPreview") } }
    @Published var textSize: TextSize { didSet { save(textSize.rawValue, "textSize") } }

    static let modelChoices: [(String, String)] = [
        ("opus", "Opus (most careful, slowest)"), ("sonnet", "Sonnet (recommended)"),
        ("haiku", "Haiku (fastest, least careful)"), ("", "Claude Code's default"),
        ("ollama:qwen3-vl:4b-instruct", "On this Mac: Qwen3-VL 4B via Ollama (free, slower)"),
        ("ollama:gemma3:4b", "On this Mac: Gemma 3 4B via Ollama (for older Ollama)"),
    ]
    static let effortChoices = ["low", "medium", "high"]

    static let defaultEnter = HotKeys.Shortcut(keyCode: kVK_ANSI_E, modifiers: controlKey | optionKey | cmdKey)
    static let defaultAnalyze = HotKeys.Shortcut(keyCode: kVK_ANSI_R, modifiers: controlKey | optionKey | cmdKey)
    static let defaultPause = HotKeys.Shortcut(keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey | cmdKey)
    static let defaultShow = HotKeys.Shortcut(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey | cmdKey)
    static let defaultAuto = HotKeys.Shortcut(keyCode: kVK_ANSI_A, modifiers: controlKey | optionKey | cmdKey)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T>(_ key: String, _ fallback: T) -> T { defaults.object(forKey: key) as? T ?? fallback }
        func shortcut(_ key: String, _ fallback: HotKeys.Shortcut) -> HotKeys.Shortcut {
            guard let pair = defaults.array(forKey: key) as? [Int], pair.count == 2 else { return fallback }
            return HotKeys.Shortcut(keyCode: pair[0], modifiers: pair[1])
        }
        model = value("model", "sonnet")
        effort = value("effort", "high")
        secondSolve = value("secondSolve", true)
        secondModel = value("secondModel", "")
        reconcile = value("reconcile", true)
        timeoutSeconds = value("timeoutSeconds", 240)
        captureInterval = value("captureInterval", 1.5)
        autoAnalyze = value("autoAnalyze", true)
        resumeOnLaunch = value("resumeOnLaunch", true)
        maxSettleSeconds = value("maxSettleSeconds", 4)
        maxLongEdge = value("maxLongEdge", 1568)
        extraDetail = value("extraDetail", true)
        changeThreshold = value("changeThreshold", 0.002)
        pixelTolerance = value("pixelTolerance", 18)
        keyDelayMilliseconds = value("keyDelay", 35)
        readBack = value("readBack", true)
        autoAdvance = value("autoAdvance", true)
        replaceExisting = value("replaceExisting", true)
        confirmUnverified = value("confirmUnverified", true)
        autoMode = value("autoMode", false)
        site = Site(rawValue: value("site", Site.deltaMath.rawValue)) ?? .deltaMath
        enterShortcut = shortcut("enterShortcut", Self.defaultEnter)
        analyzeShortcut = shortcut("analyzeShortcut", Self.defaultAnalyze)
        pauseShortcut = shortcut("pauseShortcut", Self.defaultPause)
        showShortcut = shortcut("showShortcut", Self.defaultShow)
        autoShortcut = shortcut("autoShortcut", Self.defaultAuto)
        appearance = AppearanceChoice(rawValue: value("appearance", "dark")) ?? .dark
        showPreview = value("showPreview", true)
        textSize = TextSize(rawValue: value("textSize", "regular")) ?? .regular
    }

    // MARK: - Values the other parts use

    var claudeOptions: ClaudeCLI.Options {
        ClaudeCLI.Options(model: model.isEmpty ? nil : model, effort: effort, timeoutSeconds: timeoutSeconds)
    }

    var secondOptions: ClaudeCLI.Options {
        var options = claudeOptions
        // The local model answers everything, so no Claude plan is needed.
        if !secondModel.isEmpty && !model.hasPrefix(Ollama.prefix) { options.model = secondModel }
        return options
    }

    var captureSizes: CaptureSizes {
        CaptureSizes(maxLongEdge: maxLongEdge, maxPixels: Int(Double(maxLongEdge) * Double(maxLongEdge) * 0.47), extraDetail: extraDetail)
    }

    var changeSettings: ChangeSettings {
        ChangeSettings(thumbnailWidth: 160, pixelTolerance: pixelTolerance, threshold: changeThreshold)
    }

    var entrySettings: EntrySettings {
        EntrySettings(keyDelay: keyDelayMilliseconds / 1000, readBack: readBack, autoAdvance: autoAdvance,
                      replaceExisting: replaceExisting)
    }

    func applyAppearance() {
        switch appearance {
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .system: NSApp?.appearance = nil
        }
    }

    func resetShortcuts() {
        enterShortcut = Self.defaultEnter
        analyzeShortcut = Self.defaultAnalyze
        pauseShortcut = Self.defaultPause
        showShortcut = Self.defaultShow
        autoShortcut = Self.defaultAuto
    }

    // MARK: - Saving

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
    private func save(_ shortcut: HotKeys.Shortcut, _ key: String) {
        defaults.set([shortcut.keyCode, shortcut.modifiers], forKey: key)
    }
}

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    var name: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "Match System"
        }
    }
}

enum TextSize: String, CaseIterable, Identifiable {
    case regular, large
    var id: String { rawValue }
    var name: String { self == .regular ? "Regular" : "Large" }
    var scale: CGFloat { self == .regular ? 1 : 1.15 }
}

/// Showing shortcuts like "⌃⌥⌘E".
enum ShortcutText {
    static func describe(_ shortcut: HotKeys.Shortcut) -> String {
        var text = ""
        if shortcut.modifiers & controlKey != 0 { text += "⌃" }
        if shortcut.modifiers & optionKey != 0 { text += "⌥" }
        if shortcut.modifiers & shiftKey != 0 { text += "⇧" }
        if shortcut.modifiers & cmdKey != 0 { text += "⌘" }
        return text + keyName(shortcut.keyCode)
    }

    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [
            kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let name = special[code] { return name }
        // Ask the keyboard layout which character this key types.
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return "?" }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &characters)
            return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length).uppercased() : "?"
        }
    }

    /// Carbon's modifier bits for the keys held in an AppKit key event.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var modifiers = 0
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.command) { modifiers |= cmdKey }
        return modifiers
    }
}
