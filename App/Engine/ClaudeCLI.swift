//
//  ClaudeCLI.swift
//  Asking Claude through the Claude Code command-line tool, the same way
//  Window Watcher does it (claude_bridge.py), in Swift.
//
//  There's no API key here. The app runs the `claude` program in headless
//  ("print") mode as a separate process, so it uses the Claude subscription
//  you're already logged into. Each call works like typing this in Terminal:
//
//      claude -p --output-format json --tools Read --json-schema '{...}'   (prompt on stdin)
//
//  The prompt names the screenshot files and Claude opens them with its Read
//  tool. Read is the only tool it gets, so it can't run commands or change files.
//

import Foundation

nonisolated enum ClaudeCLI {

    nonisolated struct Options: Sendable, Equatable {
        /// "sonnet", "opus", "haiku", or nil for whatever Claude Code is set to.
        var model: String?
        /// How hard Claude thinks: "low", "medium", "high".
        var effort: String
        var timeoutSeconds: Double
    }

    nonisolated enum Failure: Error, Equatable, Sendable {
        case notInstalled, notLoggedIn, tooOld, timedOut, stopped
        case failed(String)
        case badAnswer(String)

        /// A message that's safe to show you, with the fix.
        var message: String {
            switch self {
            case .notInstalled:
                return "Claude Code isn't installed (the `claude` command wasn't found). Open Terminal and run: curl -fsSL https://claude.ai/install.sh | bash, then claude auth login."
            case .notLoggedIn:
                return "Claude Code isn't logged in. Open Terminal and run: claude auth login"
            case .tooOld:
                return "Your copy of Claude Code is too old for this app. Open Terminal and run: claude update"
            case .timedOut:
                return "Claude didn't answer in time. It will try again on the next change, or press Analyze Now."
            case .stopped:
                return "The Claude call was stopped."
            case .failed(let text):
                return "Claude Code had a problem: \(text)"
            case .badAnswer(let text):
                return "Claude's answer came back in an unexpected format (\(text))."
            }
        }
    }

    // MARK: - Finding `claude`

    static func find() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["CLAUDE_BIN"], FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        // Apps opened from Finder don't get your Terminal's PATH, so also look
        // where the Claude Code installers put it (same list as Window Watcher).
        let home = NSHomeDirectory()
        let places = (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/claude" } + [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
        ]
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Checks that Claude Code is installed and logged in. Returns the
    /// problem, or nil if everything looks fine (or it can't tell).
    @concurrent static func checkSetup() async -> Failure? {
        guard let path = find() else { return .notInstalled }
        guard let output = try? await runProcess(path: path, arguments: ["auth", "status"], input: "",
                                                 directory: URL(fileURLWithPath: NSTemporaryDirectory()), timeout: 30),
              let status = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any] else {
            return nil
        }
        if let loggedIn = status["loggedIn"] as? Bool, !loggedIn { return .notLoggedIn }
        return nil
    }

    // MARK: - Asking

    /// Sends `prompt` and returns Claude's JSON answer (matching `schema`) as data.
    /// `directory` holds the screenshots; Claude runs there so Read can open them.
    /// Asks Claude once, with the screenshots attached to the message as pictures
    /// (PNG data). Claude sees them right away, with no file to open first.
    @concurrent static func ask(_ prompt: String, schema: String, pictures: [Data], in directory: URL,
                                options: Options, system: String = Prompts.systemPrompt) async throws -> Data {
        if let model = options.model, model.hasPrefix(Ollama.prefix) {
            return try await Ollama.ask(prompt, schema: schema, pictures: pictures, model: String(model.dropFirst(Ollama.prefix.count)),
                                        system: system, timeout: options.timeoutSeconds)
        }
        guard let path = find() else { throw Failure.notInstalled }
        var arguments = [
            "-p",                              // headless: answer once and exit
            "--input-format", "stream-json",   // the message (text and pictures) comes as JSON
            "--output-format", "stream-json",  // the reply comes as JSON lines; the last is the result
            "--verbose",                       // (required with stream-json)
            "--system-prompt", system,
            "--tools", "",                     // no tools: the pictures are in the message
            "--strict-mcp-config",             // skip any MCP servers you set up (faster)
            "--no-session-persistence",        // don't fill your `claude --resume` list
            "--effort", options.effort,
            "--json-schema", schema,
        ]
        if let model = options.model, !model.isEmpty {
            arguments += ["--model", model]
        }

        let output = try await runProcess(path: path, arguments: arguments, input: message(prompt, pictures: pictures),
                                          directory: directory, timeout: options.timeoutSeconds)
        return try structuredAnswer(stdout: resultLine(output.stdout), stderr: output.stderr, status: output.status)
    }

    /// The user message as one stream-json line: the text, then each picture.
    static func message(_ prompt: String, pictures: [Data]) -> String {
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        for picture in pictures {
            let jpeg = picture.starts(with: [0xFF, 0xD8])   // the Physical tab's photos
            content.append(["type": "image", "source": ["type": "base64", "media_type": jpeg ? "image/jpeg" : "image/png",
                                                         "data": picture.base64EncodedString()]])
        }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        let data = (try? JSONSerialization.data(withJSONObject: line)) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// The "result" line of a stream-json reply (or everything, if there's none, for the error message).
    static func resultLine(_ stdout: Data) -> Data {
        let lines = String(decoding: stdout, as: UTF8.self).split(separator: "\n")
        for line in lines.reversed() {
            let data = Data(line.utf8)
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["type"] as? String == "result" {
                return data
            }
        }
        return stdout
    }

    /// Pulls the JSON answer out of Claude Code's reply.
    static func structuredAnswer(stdout: Data, stderr: Data, status: Int32) throws -> Data {
        guard let reply = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else {
            let problem = String(decoding: stderr.isEmpty ? stdout : stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if problem.contains("unknown option") { throw Failure.tooOld }
            if problem.lowercased().contains("log in") || problem.lowercased().contains("logged in") { throw Failure.notLoggedIn }
            throw Failure.failed(problem.isEmpty ? "no output (exit code \(status))" : String(problem.prefix(300)))
        }
        if reply["is_error"] as? Bool == true {
            let message = String(describing: reply["result"] ?? reply["subtype"] ?? "unknown error")
            if message.lowercased().contains("login") || message.lowercased().contains("logged in") { throw Failure.notLoggedIn }
            throw Failure.failed(String(message.prefix(300)))
        }
        if let structured = reply["structured_output"], JSONSerialization.isValidJSONObject(structured) {
            return try JSONSerialization.data(withJSONObject: structured)
        }
        // Fallback: the JSON is in the text answer (possibly inside ``` fences).
        var text = (reply["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        let data = Data(text.utf8)
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw Failure.badAnswer("no JSON in the reply")
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw Failure.badAnswer(String(describing: error).prefix(200).description)
        }
    }

    // MARK: - Running a program

    nonisolated struct ProcessOutput: Sendable {
        var stdout: Data
        var stderr: Data
        var status: Int32
    }

    /// Holds a running process so a timeout or a stop can end it from another thread.
    private final class Running: @unchecked Sendable {
        let process = Process()
        let lock = NSLock()
        var timedOut = false
        var stdout = Data()
        var stderr = Data()

        func stop() {
            lock.lock(); defer { lock.unlock() }
            if process.isRunning { process.terminate() }
        }
    }

    /// The environment for `claude`: yours, minus the variables a Claude Code
    /// session sets for its own child processes (with them, a nested `claude`
    /// thinks it isn't logged in), plus the usual install folders on PATH.
    static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key == "CLAUDECODE" || (key.hasPrefix("CLAUDE_CODE_") && key != "CLAUDE_CODE_OAUTH_TOKEN") {
            environment[key] = nil
        }
        let home = NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = ((environment["PATH"].map { [$0] } ?? []) + extra).joined(separator: ":")
        return environment
    }

    @concurrent static func runProcess(path: String, arguments: [String], input: String, directory: URL,
                                       timeout: Double) async throws -> ProcessOutput {
        let running = Running()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
                let process = running.process
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.currentDirectoryURL = directory
                process.environment = environment()
                let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
                process.standardInput = inPipe
                process.standardOutput = outPipe
                process.standardError = errPipe

                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: Failure.failed("couldn't start claude: \(error.localizedDescription)"))
                        return
                    }
                    // Read both outputs at the same time, so a long answer can't fill
                    // a pipe and leave both programs waiting for each other.
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async {
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        running.lock.lock(); running.stdout = data; running.lock.unlock()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global().async {
                        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        running.lock.lock(); running.stderr = data; running.lock.unlock()
                        group.leave()
                    }
                    let writer = inPipe.fileHandleForWriting
                    try? writer.write(contentsOf: Data(input.utf8))
                    try? writer.close()

                    let timer = DispatchWorkItem {
                        running.lock.lock(); running.timedOut = true; running.lock.unlock()
                        running.stop()
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                    process.waitUntilExit()
                    timer.cancel()
                    group.wait()

                    running.lock.lock()
                    let output = ProcessOutput(stdout: running.stdout, stderr: running.stderr, status: process.terminationStatus)
                    let timedOut = running.timedOut
                    running.lock.unlock()
                    if timedOut {
                        continuation.resume(throwing: Failure.timedOut)
                    } else if process.terminationReason == .uncaughtSignal && output.stdout.isEmpty {
                        continuation.resume(throwing: Failure.stopped)
                    } else {
                        continuation.resume(returning: output)
                    }
                }
            }
        } onCancel: {
            running.stop()
        }
    }
}
