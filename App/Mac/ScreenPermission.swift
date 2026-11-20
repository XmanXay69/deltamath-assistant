//
//  ScreenPermission.swift
//  The second permission DeltaMath Assistant needs: Screen Recording, so it
//  can take screenshots of the DeltaMath window (Window Watcher needs the same
//  one). The first, Accessibility, is AutoWriter's (Permissions.swift), so it
//  can type answers.
//
//  macOS only lets *you* turn these on, and it remembers them by the app's
//  signature, which is why scripts/build.sh signs every build the same way.
//  DeltaMath Assistant gets its own switches; AutoWriter's and Window
//  Watcher's stay exactly as they are.
//

import AppKit
import CoreGraphics

nonisolated enum ScreenPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows macOS's prompt the first time and adds the app to the list in System Settings.
    static func request() {
        _ = CGRequestScreenCaptureAccess()
    }

    @MainActor static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    /// Makes macOS forget this app's Screen Recording entry and ask again. Fixes
    /// the switch looking "on" while belonging to an older copy of the app.
    static func reset() {
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "ScreenCapture", Bundle.main.bundleIdentifier ?? "com.xmanxay.DeltaMathAssistant"]
        try? reset.run()
        reset.waitUntilExit()
        request()
    }
}
