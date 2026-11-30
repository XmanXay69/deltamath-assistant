//
//  Focus.swift
//  Two Accessibility helpers on top of AutoWriter's Windows.swift:
//    - WindowMatch finds AutoWriter's WindowInfo for the window being
//      watched, so AutoWriter's "is this window still in front?" check can
//      guard the typing. Screenshots identify windows by a number and
//      Accessibility has its own handles; they're matched by that number, or
//      else by title (without Chrome's "- Google Chrome - <profile>") or place.
//    - FocusInspector asks the browser where the text cursor is: inside the
//      web page in a text box, or somewhere else like the address bar.
//

import AppKit
import ApplicationServices

/// The window number (the one screenshots use) of an Accessibility window.
/// macOS has no public call for this; this private one is the one window
/// managers like Rectangle use, and it has been stable for many years.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXWindowID {
    static func of(_ element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(element, &id) == .success && id != 0 ? id : nil
    }
}

enum WindowMatch {
    /// The Accessibility window for a captured window, or nil if it can't be found.
    /// (A full-screen window on a Space you're not looking at isn't listed by
    /// Accessibility; it's found again once you switch to it.)
    static func axWindow(for window: CaptureWindow) -> WindowInfo? {
        let candidates = Windows.allWindows().filter { $0.pid == window.pid && !$0.isMinimized }
        // The same window number: exact, whatever its title or place.
        if let same = candidates.first(where: { AXWindowID.of($0.element) == window.windowID }) {
            return same
        }
        // The same title. Chrome's own title adds "- Google Chrome - <profile>".
        let title = TitleMatcher.withoutBrowserName(window.title)
        let sameTitle = candidates.filter { $0.title == window.title || TitleMatcher.withoutBrowserName($0.title) == title }
        if sameTitle.count == 1 {
            return sameTitle[0]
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
