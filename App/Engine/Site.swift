//
//  Site.swift
//  The two sites the app works on, one tab each: DeltaMath (one question at a
//  time, Submit Answer → Yes → Next Problem) and Positive Physics (a worksheet:
//  tables of boxes and dropdowns, then Check Answers).
//

import Foundation

nonisolated enum Site: String, CaseIterable, Identifiable, Codable, Sendable {
    case deltaMath
    case positivePhysics

    var id: String { rawValue }

    var name: String {
        switch self {
        case .deltaMath: return "DeltaMath"
        case .positivePhysics: return "Positive Physics"
        }
    }

    /// A window title that looks like this site.
    func matches(title: String) -> Bool {
        let title = title.lowercased()
        switch self {
        case .deltaMath: return title.contains("deltamath")
        case .positivePhysics: return title.contains("positive physics") || title.contains("positivephysics") || title.contains("physics")
        }
    }

    /// Where the window watched last time on this tab is saved.
    var lastWindowKey: String { self == .deltaMath ? "lastWindow" : "lastWindow.\(rawValue)" }
}
