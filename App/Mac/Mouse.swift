//
//  Mouse.swift
//  One click for Auto mode (into the first answer box, and on Submit). The
//  pointer jumps there, clicks, and goes back to where it was.
//

import AppKit

enum Mouse {
    /// Clicks at a point on screen (measured from the top-left of the main screen, in points).
    static func click(at point: CGPoint) async {
        let previous = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(60))
        // A click count of 1 on both halves: browsers only count it as a click (and
        // press a button) when it says which click it is.
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            event?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(60))
        if let previous {
            CGWarpMouseCursorPosition(previous)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    /// Seconds since you last pressed a key, clicked or scrolled.
    static var secondsSinceInput: Double {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .greatestFiniteMagnitude
    }
}
