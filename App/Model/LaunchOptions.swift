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
        if let path = value("read-text") {
            // The text in a picture, read the macOS 15 way and the macOS 13/14 way, to compare.
            var output: [String: Any] = ["image": path]
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = SheetImages.load(data, maxSide: 4000) {
                output["newer"] = ScreenReader.lines(from: await ScreenReader.texts(in: image))
                output["older"] = ScreenReader.lines(from: await ScreenReader.olderTexts(in: image))
            }
            write(output, to: value("report") ?? "/tmp/deltamath-text.json")
            NSApp.terminate(nil)
            return true
        }
        if let paths = value("solve-sheet") {
            // Photos of a paper worksheet (comma-separated, one per page) solved like the Physical tab.
            let report = value("report") ?? "/tmp/deltamath-sheet.json"
            let photos = paths.split(separator: ",").compactMap { path in
                (try? Data(contentsOf: URL(fileURLWithPath: String(path)))).flatMap { SheetImages.load($0) }
            }
            // --previous=report.json starts from a saved answer; then --check double-checks the
            // whole sheet, --check-question=6 one question, and --ask="how is…" [--about=6] asks.
            var started = Date()
            var output: [String: Any] = ["photos": paths]
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            func json(_ value: some Encodable) throws -> Any { try JSONSerialization.jsonObject(with: encoder.encode(value)) }
            let note = value("note") ?? "", options = assistant.preferences.claudeOptions
            do {
                let result: SheetResult
                if let previous = value("previous") {
                    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: previous))) as? [String: Any]
                    result = try SheetResult.decode(JSONSerialization.data(withJSONObject: object?["result"] ?? [:]))
                } else {
                    result = try await SheetEngine.solve(photos: photos, note: note, options: options)
                }
                output["result"] = try json(result)
                output["seconds"] = Date().timeIntervalSince(started)
                var check = options
                check.effort = "high"
                if CommandLine.arguments.contains("--check") {
                    started = Date()
                    output["checked"] = try json(await SheetEngine.doubleCheck(result, photos: photos, note: note, options: check))
                    output["check_seconds"] = Date().timeIntervalSince(started)
                }
                if let number = value("check-question"), let question = result.questions.first(where: { $0.number == number }) {
                    started = Date()
                    output["checked_question"] = try json(await SheetEngine.doubleCheck(question, photos: photos, note: note, options: check))
                    output["check_question_seconds"] = Date().timeIntervalSince(started)
                }
                if let question = value("ask") {
                    var quick = options
                    quick.effort = "medium"
                    started = Date()
                    output["ask"] = question
                    output["about"] = value("about")
                    output["answer"] = try await SheetEngine.ask(question, about: value("about"), sheet: result,
                                                                 photos: photos, earlier: [], options: quick)
                    output["ask_seconds"] = Date().timeIntervalSince(started)
                }
                write(output, to: report)
                NSApp.terminate(nil)
                return true
            } catch let failure as ClaudeCLI.Failure {
                output["error"] = failure.message
            } catch {
                output["error"] = error.localizedDescription
            }
            output["seconds"] = Date().timeIntervalSince(started)
            write(output, to: report)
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
            guard ["practice", "auto", "physics"].contains(test) else { return false }
            assistant.begin()
            await SelfTest.run(assistant, report: value("report") ?? "/tmp/deltamath-selftest.json", auto: test == "auto", physics: test == "physics")
            if shouldQuit { NSApp.terminate(nil) }
            return true
        }
        if let path = value("snapshot") {
            if let appearance = value("appearance") {
                assistant.preferences.appearance = AppearanceChoice(rawValue: appearance) ?? .dark
            }
            if value("demo") == "physical" {
                // The Physical tab with photos (--sheet=a.png,b.png) and a --solve-sheet report.
                assistant.hasScreenRecording = true
                assistant.hasAccessibility = true
                assistant.setPhysicalTab(true)
                assistant.sheet.add(urls: (value("sheet") ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0)) })
                if let path = value("sheet-result"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let result = object["result"],
                   let json = try? JSONSerialization.data(withJSONObject: result), let sheet = try? SheetResult.decode(json) {
                    assistant.sheet.showSaved(sheet, seconds: object["seconds"] as? Double ?? 0)
                    // A double-checked sheet and a quick question, when the report has them.
                    if let checked = object["checked"], let json = try? JSONSerialization.data(withJSONObject: checked),
                       let sheet = try? SheetResult.decode(json) {
                        assistant.sheet.showSaved(sheet, seconds: object["seconds"] as? Double ?? 0)
                    }
                    if let question = object["ask"] as? String, let answer = object["answer"] as? String {
                        assistant.sheet.showSavedChat(question, about: object["about"] as? String, answer: answer)
                    }
                }
            } else {
                DemoData.show(value("demo") ?? "solution", in: assistant)
            }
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
