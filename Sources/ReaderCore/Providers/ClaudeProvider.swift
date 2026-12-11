import Foundation

/// Anthropic Messages API with server-sent events.
public struct ClaudeProvider: ModelProvider {
    public static let baseURL = URL(string: "https://api.anthropic.com")!
    public static let apiVersion = "2023-06-01"

    public var model: String
    var apiKey: String
    var transport: any StreamTransport
    var baseURL: URL

    public init(model: String, apiKey: String, transport: any StreamTransport = URLSessionTransport(),
                baseURL: URL = ClaudeProvider.baseURL) {
        self.model = model
        self.apiKey = apiKey
        self.transport = transport
        self.baseURL = baseURL
    }

    // MARK: Requests

    public static func makeRequest(model: String, apiKey: String, request: ModelRequest,
                                   baseURL: URL = baseURL) throws -> URLRequest {
        var url = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        url.httpMethod = "POST"
        url.timeoutInterval = 60
        url.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        url.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        url.setValue("application/json", forHTTPHeaderField: "content-type")
        // With a whole document, the document is its own system block marked for prompt caching, ahead of the rules.
        let system: Any
        if let doc = request.documentBlock, !doc.isEmpty {
            system = [
                ["type": "text", "text": doc, "cache_control": ["type": "ephemeral"]] as [String: Any],
                ["type": "text", "text": request.system] as [String: Any],
            ]
        } else {
            system = request.system
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": request.maxTokens,
            "stream": true,
            "system": system,
            "messages": messages(for: request),
        ]
        url.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return url
    }

    /// Chat turns; the LAST user turn carries the pictures as content blocks (description text, then the
    /// base64 PNG), ahead of the text. History turns stay plain strings.
    static func messages(for request: ModelRequest) -> [[String: Any]] {
        let lastIndex = request.turns.count - 1
        return request.turns.enumerated().map { index, turn in
            guard index == lastIndex, turn.role == .user, !request.images.isEmpty else {
                return ["role": turn.role.rawValue, "content": turn.text]
            }
            var blocks: [[String: Any]] = []
            for image in request.images {
                blocks.append(["type": "text", "text": image.description])
                blocks.append(["type": "image",
                               "source": ["type": "base64", "media_type": image.mediaType,
                                          "data": image.png.base64EncodedString()] as [String: Any]])
            }
            blocks.append(["type": "text", "text": turn.text])
            return ["role": turn.role.rawValue, "content": blocks]
        }
    }

    // MARK: Parsing (pure, tested with fixtures)

    public enum Piece: Equatable, Sendable { case text(String), thinking(String), done, ignore }

    public static func decode(event: SSEEvent) throws -> Piece {
        guard let data = event.data.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .ignore }
        switch json["type"] as? String {
        case "content_block_delta":
            if let delta = json["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String { return .text(text) }
            if let delta = json["delta"] as? [String: Any], delta["type"] as? String == "thinking_delta",
               let thought = delta["thinking"] as? String { return .thinking(thought) }
            return .ignore
        case "message_stop":
            return .done
        case "error":
            let err = json["error"] as? [String: Any]
            throw mapError(type: err?["type"] as? String, message: err?["message"] as? String ?? "")
        default:
            return .ignore
        }
    }

    /// True for the `message_delta` event whose `stop_reason` is `max_tokens`.
    public static func endedByLength(event: SSEEvent) -> Bool {
        guard let data = event.data.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "message_delta",
              let delta = json["delta"] as? [String: Any] else { return false }
        return delta["stop_reason"] as? String == "max_tokens"
    }

    /// How a stream ends: the length limit (or a missing end event) after some answer text means the answer was
    /// cut short; the length limit before any text means the model used it all thinking. No text at all and no
    /// error is left to the caller ("no text").
    static func ending(sawText: Bool, hitLength: Bool, complete: Bool) -> ReaderError? {
        if sawText { return hitLength || !complete ? .cutShort : nil }
        return hitLength ? .ranOutWhileThinking : nil
    }

    static func mapError(type: String?, message: String) -> ReaderError {
        let lower = message.lowercased()
        switch type {
        case "authentication_error": return .badAPIKey
        // The key works but may not use this model (or this feature).
        case "permission_error": return .noModelAccess
        case "rate_limit_error": return .rateLimited
        case "overloaded_error": return .overloaded
        case "invalid_request_error" where isPromptTooLong(lower): return .contextTooLong
        default: return .other(message)
        }
    }

    public static func mapHTTP(status: Int, body: String, model: String) -> ReaderError {
        let lower = body.lowercased()
        switch status {
        case 401: return .badAPIKey
        case 403: return messageType(body) == "authentication_error" ? .badAPIKey : .noModelAccess
        case 429: return .rateLimited
        case 529, 503: return .overloaded
        case 404: return .modelNotLoaded(model, .claude)
        case 400, 413:
            if isPromptTooLong(lower) || status == 413 { return .contextTooLong }
            return .other(messageField(body) ?? "Bad request.")
        default:
            return .other(messageField(body) ?? "HTTP \(status).")
        }
    }

    /// Anthropic says "prompt is too long: N tokens > M maximum"; other 400s that mention "context" (e.g. a bad
    /// `context_management` field) are not about length.
    static func isPromptTooLong(_ lowercased: String) -> Bool {
        lowercased.contains("prompt is too long") || lowercased.contains("too many tokens")
    }

    static func messageType(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (json["error"] as? [String: Any])?["type"] as? String
    }

    static func messageField(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = json["error"] as? [String: Any], let m = err["message"] as? String { return m }
        return nil
    }

    // MARK: ModelProvider

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let model = self.model, key = apiKey, transport = self.transport, base = baseURL
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try Self.makeRequest(model: model, apiKey: key, request: request, baseURL: base)
                    let (status, lines) = try await transport.open(urlRequest)
                    guard (200..<300).contains(status) else {
                        throw Self.mapHTTP(status: status, body: await ProviderHTTP.errorBody(lines), model: model)
                    }
                    var parser = SSEParser()
                    var sawText = false, hitLength = false
                    for try await line in lines {
                        try Task.checkCancellation()
                        guard let event = parser.feed(line: line) else { continue }
                        if Self.endedByLength(event: event) { hitLength = true }
                        switch try Self.decode(event: event) {
                        case .text(let t): sawText = true; continuation.yield(.text(t))
                        case .thinking(let t): continuation.yield(.thinking(t))
                        case .done: continuation.finish(throwing: Self.ending(sawText: sawText, hitLength: hitLength, complete: true)); return
                        case .ignore: break
                        }
                    }
                    try Task.checkCancellation()
                    // No `message_stop`: the connection dropped mid-answer.
                    continuation.finish(throwing: Self.ending(sawText: sawText, hitLength: hitLength, complete: false))
                } catch {
                    continuation.finish(throwing: ProviderHTTP.mapTransport(error, kind: .claude))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] {
        var url = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        url.url = URL(string: url.url!.absoluteString + "?limit=100")
        url.timeoutInterval = 20
        url.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        url.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        do {
            let (status, body) = try await transport.data(url)
            guard (200..<300).contains(status) else {
                throw Self.mapHTTP(status: status, body: String(decoding: body, as: UTF8.self), model: model)
            }
            return Self.parseModelList(body)
        } catch {
            throw ProviderHTTP.mapTransport(error, kind: .claude)
        }
    }

    public static func parseModelList(_ body: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return [] }
        return data.compactMap { $0["id"] as? String }
    }
}
