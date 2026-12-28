import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model (Apple Intelligence, macOS 26+): free, offline, nothing leaves the Mac.
/// Text only and a small context window, so prompts are trimmed to fit.
enum AppleLocalLLM {
    /// Rough character budget for instructions + prompt (the model's window is a few thousand tokens).
    static let promptBudget = 9_000

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    /// Why it can't run, in plain German, or nil when it can.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "Dieser Mac unterstützt Apple Intelligence nicht."
            case .unavailable(.appleIntelligenceNotEnabled): return "Schalte Apple Intelligence in den Systemeinstellungen ein."
            case .unavailable(.modelNotReady): return "Apples Modell wird noch geladen. Versuch es gleich nochmal."
            case .unavailable: return "Apples Modell ist gerade nicht verfügbar."
            }
        }
        #endif
        return "Apples Modell auf dem Mac braucht macOS 26 oder neuer."
    }

    /// Keeps the end of `text` (the newest part of a transcript) within `limit` characters.
    static func tail(_ text: String, limit: Int) -> String {
        text.count <= limit ? text : "…" + String(text.suffix(limit))
    }

    static func complete(prompt: String, instructions: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailable {
            let room = max(1_000, promptBudget - instructions.count)
            let session = LanguageModelSession(instructions: instructions)
            return try await session.respond(to: tail(prompt, limit: room)).content
        }
        #endif
        throw LLMService.Failure.message(unavailableReason ?? "Apples Modell ist gerade nicht verfügbar.")
    }
}

/// Anthropic's Claude over the Messages API (raw HTTP: there's no official Swift SDK).
enum AnthropicLLM {
    static let defaultModel = "claude-opus-5-6"
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// Image types the Messages API accepts.
    static let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp"]

    static func imageBlock(mime: String, data: Data) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": mime, "data": data.base64EncodedString()]]
    }

    static func request(body: [String: Any], timeout: Double) throws -> URLRequest {
        guard let key = Keychain.get(.anthropic) else {
            throw LLMService.Failure.message("Füge deinen Anthropic-Schlüssel unter Einstellungen → Services hinzu.")
        }
        var body = body
        // On a safety decline the API retries on a fitting fallback model inside the same call.
        body["fallbacks"] = "default"
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func failure(_ code: Int) -> LLMService.Failure {
        let help = code == 401 ? "Prüfe deinen Anthropic-Schlüssel." : code == 429 ? "Limit erreicht, versuch es gleich nochmal." : ""
        return .message("Anthropic HTTP \(code). \(help)")
    }

    /// The text of a Messages API response, or a readable error.
    static func text(from json: [String: Any]) throws -> String {
        if json["stop_reason"] as? String == "refusal" {
            throw LLMService.Failure.message("Claude hat diese Anfrage abgelehnt.")
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        return blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    }

    static func complete(prompt: String, instructions: String, images: [(mime: String, data: Data)] = [],
                         model: String? = nil, timeout: Double = 90) async throws -> String {
        var content: [[String: Any]] = images.filter { imageTypes.contains($0.mime) }.map { imageBlock(mime: $0.mime, data: $0.data) }
        content.append(["type": "text", "text": prompt])
        let req = try request(body: [
            "model": model ?? Settings.shared.anthropicModel,
            "max_tokens": 16_000,
            "system": instructions,
            "messages": [["role": "user", "content": content]],
        ], timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw failure(code)
        }
        return try text(from: json)
    }

    /// Streams a chat turn. `messages` are Messages API messages (user/assistant).
    static func stream(system: String, messages: [[String: Any]], model: String,
                       onText: @escaping @MainActor (String) -> Void) async throws -> String {
        let req = try request(body: [
            "model": model, "max_tokens": 64_000, "stream": true, "system": system, "messages": messages,
        ], timeout: 300)
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw failure(code) }
        var text = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:"),
                  let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                   let piece = delta["text"] as? String {
                    text += piece
                    await onText(text)
                }
            case "message_delta":
                if (event["delta"] as? [String: Any])?["stop_reason"] as? String == "refusal", text.isEmpty {
                    throw LLMService.Failure.message("Claude hat diese Anfrage abgelehnt.")
                }
            case "error":
                let message = (event["error"] as? [String: Any])?["type"] as? String ?? "unbekannt"
                throw LLMService.Failure.message("Anthropic-Fehler: \(message)")
            default:
                break
            }
        }
        return text
    }
}
