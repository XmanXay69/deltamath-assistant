//
//  Focus.swift
//  Two Accessibility helpers on top of AutoWriter's Windows.swift:
//    - WindowMatch finds AutoWriter's WindowInfo for the window being
//      watched, so AutoWriter's "is this window still in front?" check can
//      guard the typing. (Screenshots identify windows by a number, while
//      Accessibility has its own handles, so they're matched by app and title.)
//    - FocusInspector asks the browser where the text cursor is: inside the
//      web page in a text box, or somewhere else like the address bar.
//

import AppKit
import ApplicationServices

enum WindowMatch {
    /// The Accessibility window for a captured window, or nil if it can't be found.
    static func axWindow(for window: CaptureWindow) -> WindowInfo? {
        let candidates = Windows.allWindows().filter { $0.pid == window.pid && !$0.isMinimized }
        if let sameTitle = candidates.first(where: { $0.title == window.title }) {
            return sameTitle
        }
        // Titles can differ slightly; fall back to the window in the same place.
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let flipped = CGRect(x: window.frame.minX, y: mainHeight - window.frame.maxY,
                             width: window.frame.width, height: window.frame.height)
        return candidates.min { a, b in
            distance(Windows.frame(of: a), flipped) < distance(Windows.frame(of: b), flipped)
        }.flatMap { candidate in
            distance(Windows.frame(of: candidate), flipped) < 40 ? candidate : nil
        }
    }

    private static func distance(_ a: CGRect?, _ b: CGRect) -> CGFloat {
        guard let a else { return .greatestFiniteMagnitude }
        return abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

enum FocusInspector {
    nonisolated enum Place: Equatable, Sendable {
        case mathBox        // a text area inside the page (DeltaMath's math boxes use one)
        case textBox        // an ordinary text field inside the page
        case outsidePage(String)   // e.g. the address bar
        case notTyping      // focus is in the page, but not in anything you can type into
        case unknown        // the browser didn't say
    }

    /// Where the keyboard focus is in the app with this process ID.
    static func place(pid: pid_t) -> Place {
        let app = Windows.element(forApp: pid)
        guard let focused = Windows.child(app, kAXFocusedUIElementAttribute) else { return .unknown }
        let role = Windows.string(focused, kAXRoleAttribute) ?? ""
        let inPage = hasWebAreaAbove(focused)
        switch role {
        case kAXTextAreaRole:
            return inPage ? .mathBox : .outsidePage("a text area outside the page")
        case kAXTextFieldRole, kAXComboBoxRole, "AXSearchField":
            if inPage { return .textBox }
            let description = Windows.string(focused, kAXDescriptionAttribute) ?? Windows.string(focused, kAXTitleAttribute) ?? ""
            return .outsidePage(description.isEmpty ? "a text field outside the page" : "the \(description)")
        case "AXWebArea":
            return .notTyping
        default:
            if inPage {
                // Some math editors are a "group" with keyboard focus; let the read-back decide.
                return Windows.bool(focused, "AXEditableAncestor") == true ? .mathBox : .notTyping
            }
            return role.isEmpty ? .unknown : .outsidePage(role)
        }
    }

    /// True if `element` sits inside a web page (an "AXWebArea").
    private static func hasWebAreaAbove(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<40 {
            guard let node = current else { return false }
            if Windows.string(node, kAXRoleAttribute) == "AXWebArea" { return true }
            current = Windows.child(node, kAXParentAttribute)
        }
        return false
    }
}
