//
//  DeltaMathAssistantApp.swift
//  Where DeltaMath Assistant starts: the main window, Settings, and the
//  saved history.
//
//  Developer options (used by the scripts and tests, not needed day to day):
//    --solve-image=/path.png [--title="DeltaMath"] --report=/path.json
//        solves the question in a picture and writes the checked solution
//    --render-page=http://…/page.html [--fragment=q3] --out=/path.png [--size=1280x860] [--wait=3]
//        draws a web page to a picture (for test questions), no permission needed
//    --snapshot=/path.png [--demo=solution|choice|analyzing|empty] [--appearance=light]
//        a picture of the app's window with sample data
//    --key-plans=/answers.txt --out=/path.json
//        the keys it would press for each LaTeX answer (one per line), in every typing style
//    --selftest=practice --report=/path.json
//        watches the practice page in the browser, solves it, types the answers and
//        reads them back (needs both permissions; hands off while it runs)
//    --selftest=auto --report=/path.json
//        the same in Auto mode: it also clicks into the box and on Check Answer itself
//    --permission-status=/path.txt    which permissions are on
//    --quit                           quit when done
//

import AppKit
import SwiftData
import SwiftUI

@main
struct DeltaMathAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var assistant = Assistant(preferences: Preferences())

    let container: ModelContainer = {
        do {
            // Its own file. (SwiftData's default, ~/Library/Application Support/default.store,
            // is shared by every app that isn't sandboxed, like BulkBoard.)
            let folder = URL.applicationSupportDirectory.appendingPathComponent("DeltaMath Assistant", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let configuration = ModelConfiguration(url: folder.appendingPathComponent("History.store"))
            return try ModelContainer(for: HistoryItem.self, configurations: configuration)
        } catch {
            // A damaged history file shouldn't stop the app: keep this run's history in memory.
            return try! ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
    }()

    var body: some Scene {
        Window("DeltaMath Assistant", id: "main") {
            MainView(assistant: assistant)
                .background(WindowGrabber { window in
                    window.titlebarSeparatorStyle = .none
                    window.backgroundColor = NSColor(Theme.background)
                    appDelegate.mainWindow = window
                })
                .task {
                    appDelegate.assistant = assistant
                    if await LaunchOptions.handle(assistant) { return }
                    assistant.begin()
                }
        }
        .modelContainer(container)
        .defaultSize(width: 1240, height: 800)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Watch") {
                Button("Choose Window…") { assistant.showingWindowPicker = true }
                    .keyboardShortcut("o")
                Button(assistant.isPaused ? "Resume Watching" : "Pause Watching") { assistant.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(assistant.watched == nil)
                Button("Analyze Now") { assistant.analyzeNow() }
                    .keyboardShortcut("r")
                    .disabled(assistant.watched == nil || assistant.isAnalyzing)
                Divider()
                Button("Enter Answer") { assistant.enterAnswer() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!assistant.canEnter)
                Button("Stop Typing") { assistant.typer.stop() }
                    .keyboardShortcut(".")
                    .disabled(!assistant.typer.state.isWorking)
                Toggle("Auto Mode", isOn: Binding(get: { assistant.preferences.autoMode },
                                                  set: { assistant.setAutoMode($0) }))
            }
        }

        Settings {
            SettingsView(assistant: assistant)
                .onChange(of: assistant.preferences.enterShortcut) { assistant.registerShortcuts() }
                .onChange(of: assistant.preferences.analyzeShortcut) { assistant.registerShortcuts() }
                .onChange(of: assistant.preferences.pauseShortcut) { assistant.registerShortcuts() }
                .onChange(of: assistant.preferences.showShortcut) { assistant.registerShortcuts() }
                .onChange(of: assistant.preferences.autoShortcut) { assistant.registerShortcuts() }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var assistant: Assistant?
    weak var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)   // dark by default (Settings → Appearance changes it)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Stop any Claude call and any typing before quitting, so nothing is left running.
    func applicationWillTerminate(_ notification: Notification) {
        assistant?.shutdown()
    }
}

/// Hands the SwiftUI window's NSWindow to the app (to style it, and for --snapshot).
struct WindowGrabber: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { found(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
