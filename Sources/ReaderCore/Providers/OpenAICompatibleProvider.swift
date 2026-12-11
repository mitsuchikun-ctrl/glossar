import Foundation

/// OpenAI-style `/chat/completions` streaming, as served by LM Studio and Ollama.
public struct OpenAICompatibleProvider: ModelProvider {
    public var kind: ProviderKind
    public var baseURL: URL
    public var model: String
    var apiKey: String?
    var transport: any StreamTransport

    public init(kind: ProviderKind, baseURL: URL, model: String, apiKey: String? = nil,
                transport: any StreamTransport = URLSessionTransport()) {
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.transport = transport
    }

    static func authorize(_ request: inout URLRequest, apiKey: String?) {
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "authorization") }
    }

    /// Ends the prompt with an empty reasoning block so local Qwen-style models answer straight away
    /// (LM Studio ignores `enable_thinking`, `reasoning_effort` and `/no_think`).
    static let noThinkPrefill = "<think>\n\n</think>\n\n"

    /// Thinking off only works on local servers; online APIs reject or misread a trailing assistant message.
    static func prefillsNoThink(_ request: ModelRequest, kind: ProviderKind?) -> Bool {
        request.thinking == .off && kind?.isLocal == true
    }

    /// `kind` decides local-only options (thinking off); `nil` sends the plain request.
    public static func makeRequest(baseURL: URL, model: String, request: ModelRequest, apiKey: String? = nil,
                                   kind: ProviderKind? = nil) throws -> URLRequest {
        var url = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        url.httpMethod = "POST"
        // Local models can take a while to load before the first token.
        url.timeoutInterval = 120
        url.setValue("application/json", forHTTPHeaderField: "content-type")
        authorize(&url, apiKey: apiKey)
        var messages: [[String: Any]] = [["role": "system", "content": request.combinedSystem]]
        let lastIndex = request.turns.count - 1
        for (index, turn) in request.turns.enumerated() {
            // Pictures go with the LAST user turn only: description text, then an `image_url` data URL, then the text.
            if index == lastIndex, turn.role == .user, !request.images.isEmpty {
                var parts: [[String: Any]] = []
                for image in request.images {
                    parts.append(["type": "text", "text": image.description])
                    parts.append(["type": "image_url", "image_url": ["url": image.dataURL]])
                }
                parts.append(["type": "text", "text": turn.text])
                messages.append(["role": turn.role.rawValue, "content": parts])
            } else {
                messages.append(["role": turn.role.rawValue, "content": turn.text])
            }
        }
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "max_tokens": request.maxTokens,
        ]
        if prefillsNoThink(request, kind: kind) {
            messages.append(["role": "assistant", "content": noThinkPrefill])
            if kind == .ollama { body["think"] = false }
        }
        body["messages"] = messages
        url.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return url
    }

    public enum Piece: Equatable, Sendable { case text(String), thinking(String), done, ignore }

    public static func decode(data: String, model: String, kind: ProviderKind) throws -> Piece {
        if data == "[DONE]" { return .done }
        guard let raw = data.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return .ignore }
        if let err = json["error"] {
            let message = (err as? [String: Any])?["message"] as? String ?? (err as? String) ?? ""
            throw mapHTTP(status: 500, body: message, model: model, kind: kind)
        }
        guard let choices = json["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any] else { return .ignore }
        // Thinking models stream their reasoning separately: `reasoning_content` (DeepSeek, Qwen, LM Studio)
        // or `reasoning` (OpenRouter, Ollama). It is never answer text.
        for field in ["reasoning_content", "reasoning"] {
            if let thought = delta[field] as? String, !thought.isEmpty { return .thinking(thought) }
        }
        if let text = delta["content"] as? String, !text.isEmpty { return .text(text) }
        return .ignore
    }

    /// True when this chunk carries `finish_reason: "length"` (the answer hit `max_tokens`).
    public static func endedByLength(data: String) -> Bool {
        finishReason(data: data) == "length"
    }

    /// The chunk's `finish_reason` ("stop", "length", …), nil while the answer is still running.
    static func finishReason(data: String) -> String? {
        guard data.contains("finish_reason"), let raw = data.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]] else { return nil }
        return choices.first?["finish_reason"] as? String
    }

    public static func mapHTTP(status: Int, body: String, model: String, kind: ProviderKind) -> ReaderError {
        let lower = body.lowercased()
        if status == 401 || status == 403 { return .badAPIKey }
        if lower.contains("no models loaded") || lower.contains("model_not_found") || lower.contains("not loaded")
            || (lower.contains("model") && lower.contains("not found")) {
            return .modelNotLoaded(model, kind)
        }
        if lower.contains("context") && (lower.contains("length") || lower.contains("exceed") || lower.contains("overflow") || lower.contains("too long"))
            || lower.contains("n_ctx") || lower.contains("too many tokens") || status == 413 {
            return .contextTooLong
        }
        if status == 404 { return .modelNotLoaded(model, kind) }
        if status == 429 { return .rateLimited }
        return .other(Self.messageField(body) ?? (body.isEmpty ? "HTTP \(status)." : body.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    static func messageField(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = json["error"] as? [String: Any], let m = err["message"] as? String { return m }
        if let err = json["error"] as? String { return err }
        return nil
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let kind = self.kind, model = self.model, base = baseURL, transport = self.transport, key = apiKey
        return AsyncThrowingStream { continuation in
            let gate = AnswerGate()
            let task = Task {
                do {
                    let urlRequest = try Self.makeRequest(baseURL: base, model: model, request: request, apiKey: key, kind: kind)
                    let (status, lines) = try await transport.open(urlRequest)
                    guard (200..<300).contains(status) else {
                        throw Self.mapHTTP(status: status, body: await ProviderHTTP.errorBody(lines), model: model, kind: kind)
                    }
                    var parser = SSEParser()
                    // Some servers put reasoning inline as <think>…</think> in the content.
                    // A lone `</think>` is never answer text (prefill, or a model that streams reasoning separately).
                    var splitter = ThinkTagSplitter(dropStrayClose: true)
                    var sawText = false, hitLength = false
                    func yieldAll(_ events: [StreamEvent]) throws {
                        for e in events {
                            if case .text = e, !sawText {
                                // Lost the race with the deadline: it already ended the stream.
                                guard gate.startAnswer() else { throw CancellationError() }
                                sawText = true
                            }
                            continuation.yield(e)
                        }
                    }
                    var sawFinish = false
                    for try await line in lines {
                        try Task.checkCancellation()
                        guard let event = parser.feed(line: line) else { continue }
                        if Self.endedByLength(data: event.data) { hitLength = true }
                        if Self.finishReason(data: event.data) != nil { sawFinish = true }
                        switch try Self.decode(data: event.data, model: model, kind: kind) {
                        case .text(let t): try yieldAll(splitter.feed(t))
                        case .thinking(let t): continuation.yield(.thinking(t))
                        case .done:
                            try yieldAll(splitter.flush())
                            continuation.finish(throwing: ClaudeProvider.ending(sawText: sawText, hitLength: hitLength, complete: true)); return
                        case .ignore: break
                        }
                    }
                    try Task.checkCancellation()
                    try yieldAll(splitter.flush())
                    // Neither `[DONE]` nor a `finish_reason`: the connection dropped mid-answer.
                    continuation.finish(throwing: ClaudeProvider.ending(sawText: sawText, hitLength: hitLength, complete: sawFinish))
                } catch {
                    continuation.finish(throwing: ProviderHTTP.mapTransport(error, kind: kind))
                }
            }
            // Deadline for the first answer text; cancelling `task` also cancels the URLSession stream.
            let timer: Task<Void, Never>? = request.answerDeadline.map { deadline in
                Task {
                    try? await Task.sleep(for: deadline)
                    guard !Task.isCancelled, gate.timeOut() else { return }
                    continuation.finish(throwing: ReaderError.tooSlow(kind))
                    task.cancel()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                timer?.cancel()
            }
        }
    }

    public func listModels() async throws -> [String] {
        var url = URLRequest(url: baseURL.appendingPathComponent("models"))
        url.timeoutInterval = 10
        Self.authorize(&url, apiKey: apiKey)
        do {
            let (status, body) = try await transport.data(url)
            guard (200..<300).contains(status) else {
                throw Self.mapHTTP(status: status, body: String(decoding: body, as: UTF8.self), model: model, kind: kind)
            }
            return Self.parseModelList(body, kind: kind)
        } catch {
            throw ProviderHTTP.mapTransport(error, kind: kind)
        }
    }

    public static func parseModelList(_ body: Data, kind: ProviderKind? = nil) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return [] }
        var ids = data.compactMap { $0["id"] as? String }
        // Gemini's compatible endpoint prefixes ids with "models/".
        ids = ids.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
        if kind == .openAI {
            // OpenAI lists embeddings, speech, image and moderation models too; keep chat-capable families.
            let skip = ["embedding", "whisper", "tts", "dall-e", "moderation", "transcribe", "image", "realtime", "audio", "davinci", "babbage"]
            ids = ids.filter { id in !skip.contains { id.contains($0) } }
        }
        return ids.sorted()
    }
}

/// Who wins between the first answer text and the answer deadline. Exactly one of them does.
final class AnswerGate: @unchecked Sendable {
    // Safe: all access goes through the lock.
    private let lock = NSLock()
    private var state = State.waiting
    private enum State { case waiting, answering, timedOut }

    /// First answer text arrived. False if the deadline already fired.
    func startAnswer() -> Bool {
        lock.withLock {
            guard state == .waiting else { return state == .answering }
            state = .answering
            return true
        }
    }

    /// The deadline passed. False if answer text already started.
    func timeOut() -> Bool {
        lock.withLock {
            guard state == .waiting else { return false }
            state = .timedOut
            return true
        }
    }
}
