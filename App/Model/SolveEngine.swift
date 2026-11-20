//
//  SolveEngine.swift
//  From a screenshot to a checked solution:
//
//    1. Saves the screenshot (and closer views of it) as image files for Claude.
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
}

enum SolveEngine {

    /// The folder for the image files Claude reads (deleted when each question is done).
    static let jobsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("DeltaMathAssistant", isDirectory: true)

    /// Solves the question in the screenshot. `progress` is told each step ("Double-checking…").
    static func solve(full: CGImage, overview: CGImage, windowTitle: String, settings: SolveSettings,
                      progress: @escaping (String) -> Void = { _ in }) async throws -> Solution {
        let started = Date()
        let job = jobsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: job) }

        let images = try await writeImages(full: full, overview: overview, sizes: settings.sizes, to: job)
        try Task.checkCancellation()

        progress(settings.secondSolve ? "Solving it twice, separately…" : "Solving…")
        async let first = askSolve(Prompts.solve(images: images, windowTitle: windowTitle), in: job, options: settings.options)
        async let second = askSecond(images: images, windowTitle: windowTitle, in: job, settings: settings)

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
        var verification = Verifier.verify(analysis, crossCheck: cross, crossCheckRan: settings.secondSolve)

        if settings.reconcile && (verification.agreement == .disagrees || !verification.failedChecks.isEmpty) {
            progress("They disagree. Taking a third, careful look…")
            let prompt = Prompts.reconcile(images: images, windowTitle: windowTitle, first: analysis, verification: verification)
            let third = try await askSolve(prompt, in: job, options: settings.options)
            if third.readable && third.isMathQuestion {
                analysis = third
                verification = Verifier.verify(third, crossCheck: cross, crossCheckRan: settings.secondSolve, reconciled: true)
            }
        }
        let (confidence, reasons) = Verifier.confidence(analysis, verification)
        return Solution(analysis: analysis, verification: verification, confidence: confidence, reasons: reasons,
                        model: settings.options.model ?? "default", seconds: Date().timeIntervalSince(started))
    }

    /// Asks for a full solution; one retry if the JSON came back malformed.
    static func askSolve(_ prompt: String, in job: URL, options: ClaudeCLI.Options) async throws -> Analysis {
        let schema = Prompts.json(Prompts.solveSchema)
        do {
            let data = try await ClaudeCLI.ask(prompt, schema: schema, in: job, options: options)
            return try ClaudeCLI.decode(Analysis.self, from: data)
        } catch ClaudeCLI.Failure.badAnswer {
            let data = try await ClaudeCLI.ask(prompt, schema: schema, in: job, options: options)
            return try ClaudeCLI.decode(Analysis.self, from: data)
        }
    }

    /// The independent second solve, or nil if it's turned off or failed
    /// (a failed second solve only lowers the confidence; it never blocks the answer).
    static func askSecond(images: [String], windowTitle: String, in job: URL, settings: SolveSettings) async -> CrossCheck? {
        guard settings.secondSolve else { return nil }
        let prompt = Prompts.secondSolve(images: images, windowTitle: windowTitle)
        guard let data = try? await ClaudeCLI.ask(prompt, schema: Prompts.json(Prompts.secondSolveSchema), in: job,
                                                   options: settings.secondOptions) else { return nil }
        return try? ClaudeCLI.decode(CrossCheck.self, from: data)
    }

    /// Writes the overview and the closer views as PNG files; returns their full paths.
    static func writeImages(full: CGImage, overview: CGImage, sizes: CaptureSizes, to folder: URL) async throws -> [String] {
        let box = ImagesBox(full: full, overview: overview)
        return try await Task.detached(priority: .userInitiated) {
            var paths: [String] = []
            let whole = folder.appendingPathComponent("screen.png")
            try ImageTools.writePNG(box.overview, to: whole)
            paths.append(whole.path)
            let needsTiles = sizes.extraDetail && box.full.width > box.overview.width * 5 / 4
            if needsTiles {
                let names = ["top-left", "top-right", "bottom-left", "bottom-right"]
                for (name, tile) in zip(names, ImageTools.tiles(of: box.full, sizes: sizes)) {
                    let url = folder.appendingPathComponent("closer-\(name).png")
                    try ImageTools.writePNG(tile, to: url)
                    paths.append(url.path)
                }
            }
            return paths
        }.value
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
