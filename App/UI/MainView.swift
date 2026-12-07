//
//  MainView.swift
//  DeltaMath Assistant's window, left to right:
//    HISTORY     every question solved, searchable (can be hidden)
//    LIVE SCREEN the DeltaMath window being watched and the question read from it
//    SOLUTION    the answer, how sure the app is, how to enter it, and the steps
//  The toolbar on top: which window, the status, Pause and Analyze Now.
//

import SwiftUI

struct MainView: View {
    @ObservedObject var assistant: Assistant
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showHistory") private var showHistory = true
    @AppStorage("skippedTypingSetup") private var skippedTypingSetup = false

    var body: some View {
        Group {
            if !assistant.hasScreenRecording || (!assistant.hasAccessibility && !skippedTypingSetup) {
                SetupView(assistant: assistant, skippedTypingSetup: $skippedTypingSetup)
            } else {
                content
            }
        }
        .frame(minWidth: 1040, minHeight: 660)
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.text)
        .environment(\.textScale, assistant.preferences.textSize.scale)
        .onAppear {
            assistant.showMainWindow = {
                NSApp.bringForward()
                openWindow(id: "main")
            }
        }
        .sheet(isPresented: $assistant.showingWindowPicker) { WindowPickerView(assistant: assistant) }
        .alert("This answer isn't verified", isPresented: $assistant.needsEntryConfirmation) {
            Button("Type It Anyway") { assistant.enterAnswer(confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmationMessage)
        }
    }

    private var confirmationMessage: String {
        let reasons = assistant.current?.solution?.reasons.prefix(3).joined(separator: "\n") ?? ""
        return "Confidence is \(assistant.current?.solution?.confidence.label.lowercased() ?? "low"). Check the solution first.\n\n\(reasons)"
    }

    /// The tabs in the toolbar: one per site, then Physical (photos of a paper sheet).
    private enum Tab: Hashable { case site(Site), physical }

    private var tab: Binding<Tab> {
        Binding(get: { assistant.physicalTab ? .physical : .site(assistant.preferences.site) }, set: { tab in
            switch tab {
            case .physical:
                assistant.setPhysicalTab(true)
            case .site(let site):
                assistant.setPhysicalTab(false)
                assistant.switchSite(site)
            }
        })
    }

    @ViewBuilder private var content: some View {
        if assistant.physicalTab {
            PhysicalView(solver: assistant.sheet, options: assistant.preferences.claudeOptions)
                .toolbar { toolbar }
        } else {
            watchingContent
        }
    }

    private var watchingContent: some View {
        HStack(spacing: 0) {
            if showHistory {
                HistoryPanel(assistant: assistant, history: assistant.history)
                    .frame(width: 264)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider().overlay(Theme.border)
            }
            HStack(alignment: .top, spacing: 14) {
                LivePanel(assistant: assistant)
                    .frame(width: 340)
                SolutionPanel(assistant: assistant)
                    .frame(minWidth: 420, maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .animation(.smooth(duration: 0.3), value: showHistory)
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !assistant.physicalTab {
        ToolbarItem(placement: .navigation) {
            Button {
                showHistory.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help(showHistory ? "Hide History" : "Show History")
        }
        }
        ToolbarItem(placement: .navigation) {
            Picker("Tab", selection: tab) {
                ForEach(Site.allCases) { site in
                    Text(site.name).tag(Tab.site(site))
                }
                Text("Physical").tag(Tab.physical)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("DeltaMath or Positive Physics: each has its own window, question and history. Physical: photos of a paper worksheet.")
        }
        if assistant.physicalTab {
            ToolbarItem(placement: .primaryAction) {
                SettingsButton {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
        } else {
        ToolbarItem(placement: .principal) {
            Button {
                assistant.showingWindowPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "macwindow")
                        .foregroundStyle(Theme.secondary)
                    Text(assistant.watched?.label ?? "Choose the \(assistant.preferences.site.name) window…")
                        .lineLimit(1)
                        .frame(maxWidth: 320)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .buttonStyle(.dmQuiet)
            .help("Choose which window to watch")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            StatusPill(text: assistant.pill.text, active: assistant.pill.active)
            Toggle(isOn: Binding(get: { assistant.preferences.autoMode }, set: { assistant.setAutoMode($0) })) {
                Label("Auto", systemImage: "bolt.fill")
                    .labelStyle(.titleAndIcon)
            }
            .toggleStyle(.button)
            .help(assistant.preferences.autoMode
                  ? "Auto mode is on: answers are typed and submitted by themselves, and fixed if marked wrong (\(ShortcutText.describe(assistant.preferences.autoShortcut)))"
                  : "Auto mode: type and submit every answer by itself, and fix it if marked wrong (\(ShortcutText.describe(assistant.preferences.autoShortcut)))")
            Button {
                assistant.togglePause()
            } label: {
                Label(assistant.isPaused ? "Resume" : "Pause", systemImage: assistant.isPaused ? "play.fill" : "pause.fill")
            }
            .disabled(assistant.watched == nil)
            .help(assistant.isPaused ? "Resume watching (\(ShortcutText.describe(assistant.preferences.pauseShortcut)))"
                                     : "Pause watching (\(ShortcutText.describe(assistant.preferences.pauseShortcut)))")
            Button {
                assistant.reset()
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            .help("Stuck? Stop everything and read the page again from the top (⌘⇧R)")
            Button {
                assistant.analyzeNow()
            } label: {
                Label("Analyze Now", systemImage: "sparkle.magnifyingglass")
            }
            .disabled(assistant.watched == nil || assistant.isAnalyzing)
            .help("Solve what's on screen now (\(ShortcutText.describe(assistant.preferences.analyzeShortcut)))")
            SettingsButton {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings")
        }
        }
    }
}

// MARK: - Live Screen

struct LivePanel: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                windowCard
                questionCard
            }
        }
        .scrollIndicators(.never)
    }

    private var windowCard: some View {
        Card {
            HStack {
                Caption("Live screen")
                Spacer()
                if let time = assistant.lastCapture, assistant.watched != nil {
                    Text(time, style: .relative)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }
            }
            if let window = assistant.watched {
                Text(window.label)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                preview
                HStack(spacing: 8) {
                    Button(assistant.isPaused ? "Resume" : "Pause") { assistant.togglePause() }
                        .buttonStyle(.dm)
                    Button("Change Window…") { assistant.showingWindowPicker = true }
                        .buttonStyle(.dm)
                    Spacer()
                }
                if let problem = assistant.captureProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Open your \(assistant.preferences.site.name) assignment in the browser, then pick its window.")
                        .scaledFont(13)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choose Window…") { assistant.showingWindowPicker = true }
                        .buttonStyle(.dmPrimary)
                }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        if assistant.preferences.showPreview {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Theme.field)
                if let image = assistant.preview {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .transition(.opacity)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 190)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
            .overlay(alignment: .topTrailing) {
                if assistant.isPaused {
                    Chip(text: "Paused", tint: Theme.secondary).padding(8)
                }
            }
        }
    }

    private var questionCard: some View {
        Card {
            Caption("Recognized question")
            activityLine
            if let analysis = assistant.current?.solution?.analysis, analysis.readable {
                VStack(alignment: .leading, spacing: 8) {
                    Text(analysis.questionText)
                        .scaledFont(14)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !analysis.instructions.isEmpty {
                        Text(analysis.instructions)
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    answerFields(analysis)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if !assistant.isAnalyzing {
                Text(assistant.watched == nil ? "Nothing yet." : "When a question appears, it shows up here.")
                    .scaledFont(13)
                    .foregroundStyle(Theme.secondary)
            }
            if let notice = assistant.notice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(.smooth(duration: 0.3), value: assistant.current?.historyID)
    }

    @ViewBuilder private var activityLine: some View {
        switch assistant.activity {
        case .analyzing(let step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                if let started = assistant.analysisStarted {
                    Spacer()
                    Text(started, style: .timer)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }
            }
            .transition(.opacity)
        case .unreadable(let reason):
            Label(reason, systemImage: "eye.trianglebadge.exclamationmark")
                .font(.system(size: 12))
                .foregroundStyle(Theme.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .problem(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { assistant.analyzeNow() }
                    .buttonStyle(.dm)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func answerFields(_ analysis: Analysis) -> some View {
        switch analysis.answerKind {
        case .typed where !analysis.boxes.isEmpty:
            HStack(spacing: 6) {
                Image(systemName: "character.cursor.ibeam")
                    .foregroundStyle(Theme.secondary)
                Text(analysis.boxes.count == 1 ? "1 answer box" : "\(analysis.boxes.count) answer boxes")
                Text(analysis.boxes.map { $0.label.isEmpty ? "▢" : "\($0.label) ▢\($0.suffix)" }.joined(separator: "   "))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            .font(.system(size: 12))
        case .multipleChoice, .selectAll:
            Label("\(analysis.choices.count) choices", systemImage: "list.bullet.circle")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
        case .graph:
            Label("Answered on a graph", systemImage: "chart.xyaxis.line")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
        default:
            EmptyView()
        }
    }
}
