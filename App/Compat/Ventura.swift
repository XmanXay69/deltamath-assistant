//
//  Ventura.swift
//  The few things macOS 14 and newer do differently, so the app also runs on
//  macOS 13 (Ventura): bringing an app forward and opening Settings.
//

import AppKit
import SwiftUI

extension NSRunningApplication {
    /// Brings this app to the front.
    func bringForward() {
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: self)
            activate()
        } else {
            activate(options: [.activateIgnoringOtherApps])
        }
    }
}

extension NSApplication {
    /// Brings DeltaMath Assistant to the front.
    func bringForward() {
        if #available(macOS 14, *) {
            activate()
        } else {
            activate(ignoringOtherApps: true)
        }
    }
}

/// Opens the Settings window (SettingsLink on macOS 14 and newer).
struct SettingsButton<Label: View>: View {
    @ViewBuilder var label: Label

    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink { label }
        } else {
            Button {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { label }
        }
    }
}

extension View {
    /// A pulsing symbol while `active` (it just stays still on macOS 13).
    @ViewBuilder func pulsing(_ active: Bool) -> some View {
        if #available(macOS 14, *) {
            symbolEffect(.pulse, isActive: active)
        } else {
            self
        }
    }
}
