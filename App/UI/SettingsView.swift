//
//  SettingsView.swift
//  The Settings window (⌘,): AI, Monitoring, Window Watcher (capture),
//  AutoWriter (typing), Shortcuts and Appearance.
//

import Carbon.HIToolbox
import SwiftUI

struct SettingsView: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject private var preferences: Preferences

    init(assistant: Assistant) {
        self.assistant = assistant
        self.preferences = assistant.preferences
    }

    var body: some View {
        TabView {
            aiTab.tabItem { Label("AI", systemImage: "sparkles") }
            monitoringTab.tabItem { Label("Monitoring", systemImage: "eye") }
            captureTab.tabItem { Label("Window Watcher", systemImage: "camera.viewfinder") }
            typingTab.tabItem { Label("AutoWriter", systemImage: "keyboard") }
            ShortcutsTab(assistant: assistant, preferences: preferences).tabItem { Label("Shortcuts", systemImage: "command") }
            appearanceTab.tabItem { Label("Appearance", systemImage: "paintpalette") }
        }
        .frame(width: 560, height: 470)
        .environment(\.textScale, 1)
    }

    // MARK: - AI

    private var aiTab: some View {
        return Form {
            Section {
                Picker("Model", selection: $preferences.model) {
                    ForEach(Preferences.modelChoices, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Thinking effort", selection: $preferences.effort) {
                    ForEach(Preferences.effortChoices, id: \.self) { Text($0.capitalized).tag($0) }
                }
            } footer: {
                Text("Claude runs through Claude Code with your subscription, like Window Watcher. More careful settings take longer.")
            }
            Section("Accuracy") {
                Toggle("Solve every question twice, separately, and compare", isOn: $preferences.secondSolve)
                Picker("Second solve uses", selection: $preferences.secondModel) {
                    Text("The same model").tag("")
                    ForEach(Preferences.modelChoices.filter { !$0.0.isEmpty }, id: \.0) { Text($0.1).tag($0.0) }
                }
                .disabled(!preferences.secondSolve)
                Toggle("When they disagree or a check fails, take a third look", isOn: $preferences.reconcile)
                Stepper("Give up after \(Int(preferences.timeoutSeconds)) seconds", value: $preferences.timeoutSeconds, in: 60...600, step: 30)
            }
            Section("Claude Code") {
                LabeledContent("Status", value: assistant.claudeProblem ?? "Installed and logged in")
                Button("Check Again") {
                    Task { assistant.claudeProblem = (assistant.preferences.model.hasPrefix(Ollama.prefix) ? nil : await ClaudeCLI.checkSetup()?.message) }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Monitoring

    private var monitoringTab: some View {
        return Form {
            Section {
                Toggle("Solve new questions automatically", isOn: $preferences.autoAnalyze)
                Toggle("Watch the same window again when the app opens", isOn: $preferences.resumeOnLaunch)
            } footer: {
                Text("With automatic solving off, press Analyze Now (\(ShortcutText.describe(preferences.analyzeShortcut))) for each question.")
            }
            Section("Timing") {
                LabeledContent("Screenshot every") {
                    HStack {
                        Slider(value: $preferences.captureInterval, in: 0.75...5, step: 0.25)
                        Text(String(format: "%.2g s", preferences.captureInterval)).monospacedDigit().frame(width: 44)
                    }
                }
                LabeledContent("Longest wait for a page to settle") {
                    HStack {
                        Slider(value: $preferences.maxSettleSeconds, in: 2...10, step: 1)
                        Text("\(Int(preferences.maxSettleSeconds)) s").monospacedDigit().frame(width: 44)
                    }
                }
            }
            Section("Now") {
                LabeledContent("Watching", value: assistant.watched?.label ?? "Nothing")
                Button(assistant.isPaused ? "Resume Watching" : "Pause Watching") { assistant.togglePause() }
                    .disabled(assistant.watched == nil)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Window Watcher

    private var captureTab: some View {
        return Form {
            Section {
                Picker("Largest picture sent to Claude", selection: $preferences.maxLongEdge) {
                    Text("1,092 px (faster)").tag(1092)
                    Text("1,568 px (Window Watcher's size)").tag(1568)
                    Text("2,000 px").tag(2000)
                }
                Toggle("Also send closer views of big windows (sharper exponents and signs)", isOn: $preferences.extraDetail)
            } footer: {
                Text("Screenshots use Window Watcher's capture: just the DeltaMath window, even when other windows cover it.")
            }
            Section("Change detection") {
                LabeledContent("Counts as changed when") {
                    Picker("", selection: $preferences.changeThreshold) {
                        Text("0.1% of the screen changes").tag(0.001)
                        Text("0.2% (Window Watcher's default)").tag(0.002)
                        Text("0.5% (ignores small blinking)").tag(0.005)
                        Text("1%").tag(0.01)
                    }
                    .labelsHidden()
                }
                Stepper("Pixel brightness tolerance: \(preferences.pixelTolerance)", value: $preferences.pixelTolerance, in: 6...60, step: 2)
            }
            Section("Show") {
                Toggle("Live screenshot preview", isOn: $preferences.showPreview)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - AutoWriter

    private var typingTab: some View {
        return Form {
            Section {
                LabeledContent("Pause between keys") {
                    HStack {
                        Slider(value: $preferences.keyDelayMilliseconds, in: 10...120, step: 5)
                        Text("\(Int(preferences.keyDelayMilliseconds)) ms").monospacedDigit().frame(width: 52)
                    }
                }
                Toggle("Read every box back and compare it with the answer", isOn: $preferences.readBack)
                Toggle("Press Tab to move to the next box", isOn: $preferences.autoAdvance)
                Toggle("Clear boxes that already have something in them", isOn: $preferences.replaceExisting)
                Toggle("Ask before typing an answer that isn't verified", isOn: $preferences.confirmUnverified)
            } footer: {
                Text("Typing uses AutoWriter's keyboard and window code. It only types into the DeltaMath window, stops if you switch away or press Esc, and only presses Submit in Auto mode.")
            }
            Section {
                Toggle("Type and submit answers by themselves",
                       isOn: Binding(get: { preferences.autoMode }, set: { assistant.setAutoMode($0) }))
            } header: {
                Text("Auto mode")
            } footer: {
                Text("Answers everything, whatever the confidence. It waits until DeltaMath is in front and you've stopped typing, clears and types every box, reads them back, then clicks Submit Answer, Yes and Next Problem (or Next Section). Multiple choice: it clicks the right choice. Marked wrong: it solves it again and retries (up to 2 times) when the page allows, otherwise goes on. Graphs are left to you. Esc stops the typing; \(ShortcutText.describe(preferences.autoShortcut)) turns Auto mode off.")
            }
            Section("Permission") {
                LabeledContent("Accessibility", value: assistant.hasAccessibility ? "On" : "Off")
                HStack {
                    Button("Open System Settings") { Permissions.requestAccessibility(); Permissions.openAccessibilitySettings() }
                    Button("Reset Permission") { Permissions.resetAccessibility() }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Appearance

    private var appearanceTab: some View {
        return Form {
            Section {
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(AppearanceChoice.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Text size", selection: $preferences.textSize) {
                    ForEach(TextSize.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("The accent color follows System Settings → Appearance → Accent color.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Changing the shortcuts that work from any app.
private struct ShortcutsTab: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var preferences: Preferences
    @State private var recording: String?
    @State private var monitor: Any?

    var body: some View {
        Form {
            Section {
                row("Enter Answer", id: "enter", value: $preferences.enterShortcut)
                row("Analyze Now", id: "analyze", value: $preferences.analyzeShortcut)
                row("Pause / Resume Watching", id: "pause", value: $preferences.pauseShortcut)
                row("Show DeltaMath Assistant", id: "show", value: $preferences.showShortcut)
                row("Auto Mode On / Off", id: "auto", value: $preferences.autoShortcut)
                LabeledContent("Stop Typing", value: "Esc (while typing)")
            } footer: {
                Text("These work while DeltaMath is in front. Click a shortcut, then press the new keys (with ⌘, ⌥ or ⌃). Esc cancels.")
            }
            ForEach(assistant.shortcutProblems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.orange)
            }
            Button("Restore Defaults") {
                assistant.preferences.resetShortcuts()
                assistant.registerShortcuts()
            }
        }
        .formStyle(.grouped)
        .onDisappear { stopRecording() }
    }

    private func row(_ title: String, id: String, value: Binding<HotKeys.Shortcut>) -> some View {
        LabeledContent(title) {
            Button(recording == id ? "Press the new keys…" : ShortcutText.describe(value.wrappedValue)) {
                recording == id ? stopRecording() : startRecording(id, value)
            }
            .monospacedDigit()
        }
    }

    private func startRecording(_ id: String, _ value: Binding<HotKeys.Shortcut>) {
        stopRecording()
        recording = id
        // While recording, the app's own shortcuts are off so they can be chosen again.
        for shortcut in [assistant.preferences.enterShortcut, assistant.preferences.analyzeShortcut,
                         assistant.preferences.pauseShortcut, assistant.preferences.showShortcut,
                         assistant.preferences.autoShortcut] {
            HotKeys.shared.unregister(shortcut)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let modifiers = ShortcutText.carbonModifiers(event.modifierFlags)
            guard modifiers & (cmdKey | controlKey | optionKey) != 0 else { return nil }
            value.wrappedValue = HotKeys.Shortcut(keyCode: Int(event.keyCode), modifiers: modifiers)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil { assistant.registerShortcuts() }
        recording = nil
    }
}
