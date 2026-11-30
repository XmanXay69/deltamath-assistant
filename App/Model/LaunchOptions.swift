//
//  LaunchOptions.swift
//  The developer options listed in DeltaMathAssistantApp.swift. They let the
//  test scripts check the math engine on real Claude answers, make test
//  pictures of question pages, and take pictures of the app, all without
//  Screen Recording or Accessibility permission.
//

import AppKit
import SwiftUI
import WebKit

enum LaunchOptions {

    static func value(_ name: String) -> String? {
        CommandLine.arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    static var shouldQuit: Bool { CommandLine.arguments.contains("--quit") }

    /// Runs a developer option if one was given. Returns true if the app shouldn't start normally.
    static func handle(_ assistant: Assistant) async -> Bool {
        if let path = value("permission-status") {
            let text = """
            screenRecording=\(ScreenPermission.isGranted)
            accessibility=\(Permissions.hasAccessibility)
            axTrusted=\(AXIsProcessTrusted())
            postEvents=\(CGPreflightPostEventAccess())
            bundle=\(Bundle.main.bundlePath)
            """
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
            return true
        }
        if let path = value("solve-image") {
            await solveImage(path, assistant: assistant)
            NSApp.terminate(nil)
            return true
        }
        if let path = value("key-plans"), let out = value("out") {
            // One LaTeX answer per line in, the key plans for each typing style out.
            let answers = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            let plans = answers.map { latex -> [String: String] in
                var row = ["latex": latex]
                for style in EntryStyle.allCases {
                    row[style.rawValue] = MathKeys.describe(MathKeys.keys(forLatex: latex, style: style))
                }
                return row
            }
            if let data = try? JSONSerialization.data(withJSONObject: plans, options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
            return true
        }
        if let path = value("render-page"), let out = value("out") {
            await renderPage(path, out: out)
            NSApp.terminate(nil)
            return true
        }
        if let test = value("selftest") {
            guard test == "practice" || test == "auto" else { return false }
            assistant.begin()
            await SelfTest.run(assistant, report: value("report") ?? "/tmp/deltamath-selftest.json", auto: test == "auto")
            if shouldQuit { NSApp.terminate(nil) }
            return true
        }
        if let path = value("snapshot") {
            if let appearance = value("appearance") {
                assistant.preferences.appearance = AppearanceChoice(rawValue: appearance) ?? .dark
            }
            DemoData.show(value("demo") ?? "solution", in: assistant)
            try? await Task.sleep(for: .seconds(1.2))
            snapshot(to: path)
            if shouldQuit { NSApp.terminate(nil) }
            return true
        }
        return false
    }

    // MARK: - --solve-image

    private static func solveImage(_ path: String, assistant: Assistant) async {
        let report = value("report") ?? (path + ".json")
        var output: [String: Any] = ["image": path]
        guard let source = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            output["error"] = "Couldn't open the image"
            write(output, to: report)
            return
        }
        let preferences = assistant.preferences
        if let model = value("model") { preferences.model = model == "default" ? "" : model }
        if let effort = value("effort") { preferences.effort = effort }
        if value("second") == "off" { preferences.secondSolve = false }
        let sizes = preferences.captureSizes
        let settings = SolveSettings(options: preferences.claudeOptions, secondOptions: preferences.secondOptions,
                                     secondSolve: preferences.secondSolve, reconcile: preferences.reconcile, sizes: sizes)
        var steps: [String] = []
        do {
            let solution = try await SolveEngine.solve(full: source, overview: ImageTools.fit(source, sizes: sizes),
                                                       windowTitle: value("title") ?? "DeltaMath", settings: settings) { step in
                steps.append(step)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(solution), let object = try? JSONSerialization.jsonObject(with: data) {
                output["solution"] = object
            }
            output["steps"] = steps
            output["keys"] = solution.analysis.boxes.map {
                ["latex": $0.answerLatex,
                 "mathCommands": MathKeys.describe(MathKeys.keys(forLatex: $0.answerLatex, style: .mathCommands)),
                 "mathBasic": MathKeys.describe(MathKeys.keys(forLatex: $0.answerLatex, style: .mathBasic))]
            }
        } catch let failure as ClaudeCLI.Failure {
            output["error"] = failure.message
        } catch {
            output["error"] = error.localizedDescription
        }
        write(output, to: report)
    }

    private static func write(_ object: [String: Any], to path: String) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: - --render-page

    private static func renderPage(_ path: String, out: String) async {
        let size = (value("size") ?? "1280x860").split(separator: "x").compactMap { Double($0) }
        let frame = CGRect(x: 0, y: 0, width: size.first ?? 1280, height: size.count > 1 ? size[1] : 860)
        // A web view only draws in a window that's on screen, so this shows
        // one for a few seconds, then closes it.
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let webView = WKWebView(frame: frame)
        window.contentView = webView
        window.center()
        window.orderFrontRegardless()
        // An http:// address (like the practice page's server) or a file path.
        // "--fragment=q3" adds "#q3", which picks a question on the practice page.
        let base = path.hasPrefix("http") ? URL(string: path)! : URL(fileURLWithPath: path)
        let target = value("fragment").map { URL(string: base.absoluteString + "#" + $0)! } ?? base
        if base.isFileURL {
            webView.loadFileURL(target, allowingReadAccessTo: base.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: target))
        }
        try? await Task.sleep(for: .seconds(Double(value("wait") ?? "3") ?? 3))
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        if let image = try? await webView.takeSnapshot(configuration: configuration),
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            try? ImageTools.writePNG(cg, to: URL(fileURLWithPath: out))
        }
        window.close()
    }

    // MARK: - --snapshot

    private static func snapshot(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let frameView = window.contentView?.superview else { return }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
