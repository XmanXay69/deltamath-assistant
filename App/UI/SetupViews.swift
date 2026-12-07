//
//  SetupViews.swift
//  The one-time setup screen (the two permissions and Claude Code), and the
//  window picker.
//

import SwiftUI

struct SetupView: View {
    @ObservedObject var assistant: Assistant
    @Binding var skippedTypingSetup: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "function")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("Set up DeltaMath Assistant")
                    .font(.system(size: 22, weight: .semibold))
                Text("macOS asks you to allow two things, once. Only you can switch them on.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.top, 30)

            VStack(spacing: 12) {
                step(number: 1, title: "Screen Recording", done: assistant.hasScreenRecording,
                     detail: "Lets the app take screenshots of the DeltaMath window to read the question. Nothing leaves your Mac except the screenshots sent to Claude.",
                     open: { ScreenPermission.request(); ScreenPermission.openSettings() },
                     reset: { ScreenPermission.reset() })
                step(number: 2, title: "Accessibility", done: assistant.hasAccessibility,
                     detail: "Lets the app type answers into DeltaMath when you press Enter Answer (the same permission AutoWriter uses). You can skip this and only read solutions.",
                     open: { Permissions.requestAccessibility(); Permissions.openAccessibilitySettings() },
                     reset: { Permissions.resetAccessibility() })
                claudeStep
            }
            .frame(maxWidth: 560)

            HStack(spacing: 10) {
                Button("Quit & Reopen") { Permissions.quitAndReopen() }
                    .buttonStyle(.dm)
                    .help("macOS sometimes applies a new permission only after the app restarts")
                if assistant.hasScreenRecording && !assistant.hasAccessibility {
                    Button("Skip Typing for Now") { skippedTypingSetup = true }
                        .buttonStyle(.dm)
                }
            }
            Text("Switch on but still seeing this? Click Reset, switch it on again, then Quit & Reopen.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func step(number: Int, title: String, done: Bool, detail: String,
                      open: @escaping () -> Void, reset: @escaping () -> Void) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                    .font(.system(size: 22))
                    .foregroundStyle(done ? Theme.green : Theme.accent)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !done {
                        HStack(spacing: 8) {
                            Button("Open System Settings", action: open).buttonStyle(.dmPrimary)
                            Button("Reset", action: reset).buttonStyle(.dm)
                        }
                        .padding(.top, 2)
                    }
                }
                Spacer()
            }
        }
        .animation(.smooth, value: done)
    }

    private var claudeStep: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: assistant.claudeProblem == nil ? "checkmark.circle.fill" : "3.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(assistant.claudeProblem == nil ? Theme.green : Theme.accent)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude Code").font(.system(size: 15, weight: .semibold))
                    Text(assistant.claudeProblem ?? "Installed and logged in. Questions are solved with your Claude subscription, like Window Watcher (no API key).")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
    }
}

struct WindowPickerView: View {
    @ObservedObject var assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Choose the window to watch")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    Task { loading = true; await assistant.refreshWindows(); loading = false }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.dmQuiet)
                .help("Refresh the list")
            }
            Text("Windows on this desktop. \(assistant.preferences.site.name) windows are at the top. Minimized windows can't be watched.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(assistant.availableWindows) { window in
                        Button {
                            assistant.choose(window)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: window.looks(like: assistant.preferences.site) ? "function" : "macwindow")
                                    .foregroundStyle(window.looks(like: assistant.preferences.site) ? Theme.accent : Theme.secondary)
                                    .frame(width: 18)
                                Text(window.label).lineLimit(1)
                                Spacer()
                                if window.looks(like: assistant.preferences.site) { Chip(text: assistant.preferences.site.name) }
                                if window.windowID == assistant.watched?.windowID {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                            .font(.system(size: 13))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PickerRowStyle())
                    }
                    if assistant.availableWindows.isEmpty && !loading {
                        Text(assistant.captureProblem ?? "No windows found. Open \(assistant.preferences.site.name) in your browser and refresh.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                            .padding()
                    }
                }
            }
            .frame(height: 300)

            HStack {
                if assistant.watched != nil {
                    Button("Stop Watching") { assistant.stopWatching(); dismiss() }
                        .buttonStyle(.dm)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.dm)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(Theme.background)
        .task {
            await assistant.refreshWindows()
            loading = false
        }
    }
}

private struct PickerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PickerRow(configuration: configuration)
    }

    private struct PickerRow: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(hovering ? Theme.button : Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .onHover { hovering = $0 }
        }
    }
}
