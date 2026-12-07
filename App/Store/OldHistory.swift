//
//  OldHistory.swift
//  How versions up to 0.2.4 kept history (SwiftData, macOS 14 and newer).
//  Kept only to bring that history into History.json once; never written.
//

import Foundation
import SwiftData

@available(macOS 14, *)
@Model
final class HistoryItem {
    var date: Date
    var windowTitle: String
    var topic: String
    var subtopic: String
    var questionText: String
    var finalAnswer: String
    var confidence: String
    var verified: Bool
    /// "accepted" or "rejected" when DeltaMath showed whether the answer was right.
    var feedback: String?
    /// True once the app typed the answer into DeltaMath.
    var entered: Bool
    /// The whole Solution as JSON (steps, checks, second solve).
    var solutionData: Data
    @Attribute(.externalStorage) var thumbnail: Data?
    /// Which tab it was solved on (Site's raw value); nil for DeltaMath (saved before tabs).
    var site: String?
    /// Lowercased question, answer and topic, for searching.
    var searchText: String

    init(solution: Solution, windowTitle: String, thumbnail: Data?) {
        date = Date()
        self.windowTitle = windowTitle
        topic = solution.analysis.topic.rawValue
        subtopic = solution.analysis.subtopic
        questionText = solution.analysis.questionText
        finalAnswer = solution.analysis.finalAnswer
        confidence = solution.confidence.rawValue
        verified = solution.isVerified
        feedback = nil
        entered = false
        solutionData = Data()
        self.thumbnail = thumbnail
        searchText = ""
    }
}

@available(macOS 14, *)
enum OldHistory {
    /// The history saved by 0.2.4 and older, oldest first, with each one's thumbnail.
    static func load(from url: URL) -> [(HistoryEntry, Data?)] {
        guard FileManager.default.fileExists(atPath: url.path),
              let container = try? ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(url: url)),
              let items = try? ModelContext(container).fetch(FetchDescriptor<HistoryItem>(sortBy: [SortDescriptor(\.date)]))
        else { return [] }
        return items.map { item in
            let entry = HistoryEntry(date: item.date, windowTitle: item.windowTitle, topic: item.topic, subtopic: item.subtopic,
                                     questionText: item.questionText, finalAnswer: item.finalAnswer,
                                     confidence: item.confidence, verified: item.verified, feedback: item.feedback,
                                     entered: item.entered, solutionData: item.solutionData, site: item.site,
                                     searchText: item.searchText)
            return (entry, item.thumbnail)
        }
    }
}
