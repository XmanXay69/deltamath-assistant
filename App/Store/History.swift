//
//  History.swift
//  Every question the app solved, kept on your Mac (SwiftData) so you can
//  look back at the explanations and search them.
//

import Foundation
import SwiftData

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
        solutionData = (try? JSONEncoder().encode(solution)) ?? Data()
        self.thumbnail = thumbnail
        searchText = [solution.analysis.questionText, solution.analysis.finalAnswer, solution.analysis.topic.rawValue,
                      solution.analysis.subtopic, solution.analysis.course].joined(separator: " ").lowercased()
    }

    var solution: Solution? { try? JSONDecoder().decode(Solution.self, from: solutionData) }

    func matches(_ search: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        return words.allSatisfy { searchText.contains($0) }
    }
}
