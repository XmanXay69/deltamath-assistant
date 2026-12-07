//
//  History.swift
//  Every question the app solved, kept on your Mac so you can look back at the
//  explanations and search them: ~/Library/Application Support/DeltaMath
//  Assistant/History.json, with each question's picture in Thumbnails/.
//  (A plain file rather than SwiftData, so it works on macOS 13.)
//

import Combine
import Foundation

typealias HistoryID = UUID

/// One solved question.
final class HistoryEntry: Identifiable, Codable {
    var id = HistoryID()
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
    /// Which tab it was solved on (Site's raw value); nil for DeltaMath (saved before tabs).
    var site: String?
    /// Lowercased question, answer and topic, for searching.
    var searchText: String

    init(date: Date, windowTitle: String, topic: String, subtopic: String, questionText: String, finalAnswer: String,
         confidence: String, verified: Bool, feedback: String?, entered: Bool, solutionData: Data, site: String?,
         searchText: String) {
        self.date = date
        self.windowTitle = windowTitle
        self.topic = topic
        self.subtopic = subtopic
        self.questionText = questionText
        self.finalAnswer = finalAnswer
        self.confidence = confidence
        self.verified = verified
        self.feedback = feedback
        self.entered = entered
        self.solutionData = solutionData
        self.site = site
        self.searchText = searchText
    }

    convenience init(solution: Solution, windowTitle: String, site: Site) {
        let analysis = solution.analysis
        self.init(date: Date(), windowTitle: windowTitle, topic: analysis.topic.rawValue, subtopic: analysis.subtopic,
                  questionText: analysis.questionText, finalAnswer: analysis.finalAnswer,
                  confidence: solution.confidence.rawValue, verified: solution.isVerified, feedback: nil, entered: false,
                  solutionData: (try? JSONEncoder().encode(solution)) ?? Data(), site: site.rawValue,
                  searchText: [analysis.questionText, analysis.finalAnswer, analysis.topic.rawValue, analysis.subtopic,
                               analysis.course].joined(separator: " ").lowercased())
    }

    var solution: Solution? { try? JSONDecoder().decode(Solution.self, from: solutionData) }

    func matches(_ search: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        return words.allSatisfy { searchText.contains($0) }
    }
}

/// The saved questions, newest first.
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [HistoryEntry] = []
    /// Where it's kept; nil keeps it in memory only.
    let folder: URL?

    static let defaultFolder = URL.applicationSupportDirectory.appendingPathComponent("DeltaMath Assistant", isDirectory: true)

    init(folder: URL? = HistoryStore.defaultFolder) {
        self.folder = folder
        guard let file else { return }
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            items = saved
        } else if !FileManager.default.fileExists(atPath: file.path) {
            bringOverOldHistory()
        }
    }

    private var file: URL? { folder?.appendingPathComponent("History.json") }
    private var thumbnails: URL? { folder?.appendingPathComponent("Thumbnails", isDirectory: true) }

    func item(_ id: HistoryID?) -> HistoryEntry? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    func add(_ entry: HistoryEntry, thumbnail: Data?, saving: Bool = true) {
        items.insert(entry, at: 0)
        if let thumbnail, let thumbnails {
            try? FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
            try? thumbnail.write(to: thumbnails.appendingPathComponent("\(entry.id).jpg"))
        }
        if saving { save() }
    }

    /// After changing an entry (its feedback, say).
    func changed() {
        objectWillChange.send()
        save()
    }

    func delete(_ entry: HistoryEntry) {
        items.removeAll { $0.id == entry.id }
        if let thumbnails { try? FileManager.default.removeItem(at: thumbnails.appendingPathComponent("\(entry.id).jpg")) }
        save()
    }

    func deleteAll() {
        items = []
        if let thumbnails { try? FileManager.default.removeItem(at: thumbnails) }
        save()
    }

    private func save() {
        guard let folder, let file else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: file, options: .atomic)
    }

    /// The first time: the history 0.2.4 and older kept with SwiftData (left in place, untouched).
    private func bringOverOldHistory() {
        guard #available(macOS 14, *), let folder else { return }
        let old = OldHistory.load(from: folder.appendingPathComponent("History.store"))
        guard !old.isEmpty else { return }
        for (entry, thumbnail) in old { add(entry, thumbnail: thumbnail, saving: false) }
        save()
    }
}
