//
//  SolveEngine.swift
//  From a screenshot to a checked solution:
//
//    1. Turns the screenshot into a picture for Claude (plus closer views of
//       its quarters when an earlier look said the screen was unclear).
//    2. Asks Claude to solve it, and at the same time, separately, to solve
//       it again from scratch (the second solve never sees the first).
//    3. Works out Claude's checks itself and compares the two solves (Verifier).
//    4. If they disagree or a check failed: asks a third time with both
//       answers and the problems, then checks that answer the same way.
//    5. Decides the confidence.
//
//  Used by the app for every new question, and by `--solve-image` for tests.
//

import AppKit
import Foundation

nonisolated struct SolveSettings: Sendable {
    var options: ClaudeCLI.Options
    var secondOptions: ClaudeCLI.Options
    var secondSolve: Bool
    var reconcile: Bool
    var sizes: CaptureSizes
    var site: Site = .deltaMath
}

enum SolveEngine {

    /// The empty folder each Claude call runs in (deleted when each question is done).
    static let jobsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("DeltaMathAssistant", isDirectory: true)

    /// Solves the question in the screenshot. `progress` is told each step ("Double-checking…").
    /// `closerViews`: also send close-ups of the window's quarters (after an unclear first look).
    static func solve(full: CGImage, overview: CGImage, windowTitle: String, settings: SolveSettings,
                      closerViews: Bool = false, note: String? = nil,
                      progress: @escaping (String) -> Void = { _ in }) async throws -> Solution {
        let started = Date()
        let job = jobsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: job) }

        let pictures = try await pictures(full: full, overview: overview, sizes: settings.sizes, closerViews: closerViews)
        try Task.checkCancellation()

        progress(settings.secondSolve ? "Solving it twice, separately…" : "Solving…")
        async let first = askSolve(Prompts.solve(pictures: pictures.count, windowTitle: windowTitle, site: settings.site, extraNote: note),
                                   pictures: pictures, in: job, options: settings.options, site: settings.site)
        async let second = askSecond(pictures: pictures, windowTitle: windowTitle, in: job, settings: settings)

        var analysis = try await first
        guard analysis.readable, analysis.isMathQuestion else {
            // Nothing to check. (The second solve is stopped when this function returns.)
            let verification = Verifier.verify(analysis, crossCheck: nil, crossCheckRan: false)
            return Solution(analysis: analysis, verification: verification, confidence: .low,
                            reasons: [analysis.isMathQuestion ? "Couldn't read: \(analysis.unreadableReason)" : "No math question on screen"],
                            model: settings.options.model ?? "default", seconds: Date().timeIntervalSince(started))
        }
        progress(settings.secondSolve ? "Comparing the two solves…" : "Checking the answer…")
        let cross = await second
        var verification = Verifier.verify(analysis, crossCheck: cross, crossCheckRan: settings.secondSolve,
                                           looseDropdowns: settings.site == .positivePhysics)

        if settings.reconcile && (verification.agreement == .disagrees || !verification.failedChecks.isEmpty) {
            progress("They disagree. Taking a third, careful look…")
            let prompt = Prompts.reconcile(pictures: pictures.count, windowTitle: windowTitle, site: settings.site,
                                           first: analysis, verification: verification)
            let third = try await askSolve(prompt, pictures: pictures, in: job, options: settings.options, site: settings.site)
            if third.readable && third.isMathQuestion {
                analysis = third
                verification = Verifier.verify(third, crossCheck: cross, crossCheckRan: settings.secondSolve, reconciled: true,
                                               looseDropdowns: settings.site == .positivePhysics)
            }
        }
        let (confidence, reasons) = Verifier.confidence(analysis, verification)
        return Solution(analysis: analysis, verification: verification, confidence: confidence, reasons: reasons,
                        model: settings.options.model ?? "default", seconds: Date().timeIntervalSince(started))
    }

    /// Asks for a full solution; one retry if the JSON came back malformed.
    static func askSolve(_ prompt: String, pictures: [Data], in job: URL, options: ClaudeCLI.Options,
                         site: Site = .deltaMath) async throws -> Analysis {
        let schema = Prompts.json(Prompts.solveSchema)
        let system = Prompts.systemPrompt(for: site)
        do {
            let data = try await ClaudeCLI.ask(prompt, schema: schema, pictures: pictures, in: job, options: options, system: system)
            return try ClaudeCLI.decode(Analysis.self, from: data)
        } catch ClaudeCLI.Failure.badAnswer {
            let data = try await ClaudeCLI.ask(prompt, schema: schema, pictures: pictures, in: job, options: options, system: system)
            return try ClaudeCLI.decode(Analysis.self, from: data)
        }
    }

    /// The independent second solve, or nil if it's turned off or failed
    /// (a failed second solve only lowers the confidence; it never blocks the answer).
    static func askSecond(pictures: [Data], windowTitle: String, in job: URL, settings: SolveSettings) async -> CrossCheck? {
        guard settings.secondSolve else { return nil }
        let prompt = Prompts.secondSolve(pictures: pictures.count, windowTitle: windowTitle, site: settings.site)
        guard let data = try? await ClaudeCLI.ask(prompt, schema: Prompts.json(Prompts.secondSolveSchema), pictures: pictures,
                                                   in: job, options: settings.secondOptions,
                                                   system: Prompts.systemPrompt(for: settings.site)) else { return nil }
        return try? ClaudeCLI.decode(CrossCheck.self, from: data)
    }

    /// The pictures for Claude, as PNG data: the whole window, then (only when asked
    /// for, and only for a big window) closer views of its four quarters.
    static func pictures(full: CGImage, overview: CGImage, sizes: CaptureSizes, closerViews: Bool) async throws -> [Data] {
        let box = ImagesBox(full: full, overview: overview)
        return try await Task.detached(priority: .userInitiated) {
            guard let whole = ImageTools.pngData(box.overview) else { throw CaptureError.failed("couldn't prepare the screenshot") }
            var pictures = [whole]
            if closerViews && sizes.extraDetail && box.full.width > box.overview.width * 5 / 4 {
                pictures += ImageTools.tiles(of: box.full, sizes: sizes).compactMap(ImageTools.pngData)
            }
            return pictures
        }.value
    }

    /// Positive Physics: which of a dropdown's real choices is right (text only, no pictures).
    /// The choice, or why there's none.
    static func pickChoice(question: String, box: Analysis.AnswerBox, choices: [String],
                           options: ClaudeCLI.Options) async -> (choice: String?, problem: String?) {
        let job = jobsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: job) }
        do {
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            let prompt = Prompts.pickChoice(question: question, label: box.label, suffix: box.suffix,
                                            expected: box.answerLatex, choices: choices)
            let data = try await ClaudeCLI.ask(prompt, schema: Prompts.json(Prompts.pickChoiceSchema), pictures: [], in: job,
                                               options: options, system: Prompts.systemPrompt(for: .positivePhysics))
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let choice = (object?["choice"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            return choice.isEmpty ? (nil, "Claude said none fit") : (choice, nil)
        } catch let failure as ClaudeCLI.Failure {
            return (nil, failure.message)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Deletes image folders left behind by an earlier run that didn't close normally.
    static func cleanOldJobs() {
        try? FileManager.default.removeItem(at: jobsFolder)
    }

    private final class ImagesBox: @unchecked Sendable {
        let full: CGImage
        let overview: CGImage
        init(full: CGImage, overview: CGImage) { self.full = full; self.overview = overview }
    }
}
