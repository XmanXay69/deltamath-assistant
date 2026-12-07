//
//  Ollama.swift
//  A model running on this Mac through Ollama (ollama.com) instead of Claude: free,
//  needs no Claude plan, fits in 8 GB of memory, but much slower and less careful.
//  Picked in Settings → AI → Model. Needs Ollama open and `ollama pull qwen3-vl:4b-instruct` once.
//

import Foundation

nonisolated enum Ollama {
    static let prefix = "ollama:"
    static let chat = URL(string: "http://127.0.0.1:11434/api/chat")!

    /// The same question ClaudeCLI.ask asks, answered with JSON in the same shape.
    @concurrent static func ask(_ prompt: String, schema: String, pictures: [Data], model: String,
                                system: String, timeout: Double) async throws -> Data {
        var message: [String: Any] = ["role": "user", "content": prompt]
        if !pictures.isEmpty { message["images"] = pictures.map { $0.base64EncodedString() } }
        var body: [String: Any] = [
            "model": model, "stream": false,
            "messages": [["role": "system", "content": system], message],
            "options": ["temperature": 0, "num_ctx": 12288],
        ]
        if let format = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) { body["format"] = format }
        // A small Mac can take minutes per question.
        var request = URLRequest(url: chat, timeoutInterval: max(timeout, 900))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw ClaudeCLI.Failure.stopped
        } catch let error as URLError where error.code == .timedOut {
            throw ClaudeCLI.Failure.timedOut
        } catch is CancellationError {
            throw ClaudeCLI.Failure.stopped
        } catch {
            throw ClaudeCLI.Failure.failed("Ollama isn't running. Install it from ollama.com and open it, then run this in Terminal once: ollama pull \(model)")
        }
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let error = reply?["error"] as? String {
            throw ClaudeCLI.Failure.failed(error.contains("not found")
                ? "The local model isn't downloaded yet. Run this in Terminal: ollama pull \(model)"
                : "Ollama: \(error)")
        }
        guard let content = (reply?["message"] as? [String: Any])?["content"] as? String, !content.isEmpty else {
            throw ClaudeCLI.Failure.badAnswer("the local model sent back nothing")
        }
        return Data(content.utf8)
    }
}
