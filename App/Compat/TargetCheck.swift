//
//  TargetCheck.swift
//  From AutoWriter's App/Core/Typist.swift (the rest of that file, the Typist
//  itself, needs macOS 14 and DeltaMath Assistant doesn't use it).
//

import Foundation

/// Whether it's safe to type right now, and if not, why (shown to you).
enum TargetCheck: Equatable {
    case ready
    case notReady(String)
}
