import Foundation

/// Words in a tool's error text that tell the cases apart. The wording is not documented, so this is
/// deliberately loose; anything unmatched is shown as the tool's own message.
enum SubscriptionErrors {
    static func map(_ text: String, kind: ProviderKind, model: String) -> ReaderError {
        let lower = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { lower.contains($0) } }
        if has("not logged in", "/login", "please log in", "please sign in", "not signed in", "not authenticated",
               "unauthorized", "invalid api key", "authentication", "401", "log in again", "login required", "codex login") {
            return .toolNotSignedIn(kind)
        }
        if has("usage limit", "limit reached", "rate limit", "rate_limit", "quota", "out of credits", "too many requests",
               "429", "exhausted", "hit your limit") {
            return .toolLimitReached(kind)
        }
        if has("overloaded", "529") { return .overloaded }
        if has("model"), has("not found", "not supported", "does not exist", "unknown model", "invalid model", "not available") {
            return .modelNotLoaded(model, kind)
        }
        if has("context", "too long", "prompt is too long") { return .contextTooLong }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .other(String(trimmed.prefix(160)))
    }
}

private func parseObject(_ line: String) -> [String: Any]? {
    guard let data = line.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

/// `claude -p --output-format stream-json --verbose --include-partial-messages`, one JSON object per line:
/// `stream_event` wraps the Messages-API events (`content_block_delta` with `text_delta` / `thinking_delta`),
/// `assistant` repeats each finished block, and `result` ends the run (`is_error`, `result`).
public struct ClaudeCodeStreamDecoder: Sendable {
    let model: String
    private var sawStreamedText = false
    private var sawText = false
    public private(set) var finished = false

    public init(model: String) { self.model = model }

    public mutating func feed(_ line: String) throws -> [StreamEvent] {
        guard let json = parseObject(line) else { return [] }
        switch json["type"] as? String {
        case "stream_event":
            guard let event = json["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any] else { return [] }
            if delta["type"] as? String == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                sawStreamedText = true
                sawText = true
                return [.text(text)]
            }
            if delta["type"] as? String == "thinking_delta", let thought = delta["thinking"] as? String {
                return [.thinking(thought)]
            }
            return []
        case "assistant":
            // Only a fallback for a build that doesn't send partial messages: otherwise this repeats the deltas.
            guard !sawStreamedText, let message = json["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { return [] }
            let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.filter { !$0.isEmpty }
            if !texts.isEmpty { sawText = true }
            return texts.map { .text($0) }
        case "result":
            finished = true
            let result = json["result"] as? String ?? ""
            if json["is_error"] as? Bool == true {
                throw SubscriptionErrors.map(result, kind: .claudeCode, model: model)
            }
            // A run that produced no streamed text still carries the final text here.
            return !sawText && !result.isEmpty ? [.text(result)] : []
        default:
            return []
        }
    }
}

/// `codex exec --json`: JSONL events. Codex sends whole messages (`item.completed` with an `agent_message` item),
/// not token deltas. Both the current shape (`item.*`, `turn.failed`) and the older `{"msg": {...}}` wrapper are read.
public struct CodexEventDecoder: Sendable {
    let model: String
    private var sawText = false
    private var lastError = ""
    public private(set) var finished = false

    public init(model: String) { self.model = model }

    public mutating func feed(_ line: String) throws -> [StreamEvent] {
        guard var json = parseObject(line) else { return [] }
        if let inner = json["msg"] as? [String: Any] { json = inner }
        let type = json["type"] as? String ?? ""
        switch type {
        case "item.completed":
            guard let item = json["item"] as? [String: Any], let text = item["text"] as? String, !text.isEmpty else { return [] }
            switch item["type"] as? String {
            case "agent_message":
                defer { sawText = true }
                return [.text(sawText ? "\n\n" + text : text)]
            case "reasoning":
                return [.thinking(text)]
            default:
                return []
            }
        case "agent_message":
            guard let text = json["message"] as? String, !text.isEmpty else { return [] }
            defer { sawText = true }
            return [.text(sawText ? "\n\n" + text : text)]
        case "agent_reasoning":
            return (json["text"] as? String).map { [.thinking($0)] } ?? []
        case "error":
            // Often a transient "Reconnecting…" notice; only the final failure ends the run.
            lastError = json["message"] as? String ?? lastError
            return []
        case "turn.failed", "task_failed":
            let err = (json["error"] as? [String: Any])?["message"] as? String ?? json["message"] as? String ?? lastError
            throw SubscriptionErrors.map(err, kind: .codexCLI, model: model)
        case "turn.completed", "task_complete":
            finished = true
            return []
        default:
            return []
        }
    }

    /// For a non-zero exit with no `turn.failed` seen: the last `error` event's text, if any.
    public var pendingError: String { lastError }
}

/// `agy --output-format json`: one JSON document with the whole answer (its exact shape is not documented, so the
/// text is looked up under the usual keys; plain text output is accepted as is).
public enum AgyOutputDecoder {
    static let textKeys = ["result", "response", "text", "output", "content", "message", "answer", "final_response"]

    public static func decode(_ output: String, model: String) throws -> [StreamEvent] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let data = trimmed.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else {
            return [.text(trimmed)]   // not JSON: the plain answer
        }
        if let dict = json as? [String: Any] {
            if let err = errorText(dict) { throw SubscriptionErrors.map(err, kind: .geminiAgy, model: model) }
            if dict["is_error"] as? Bool == true, let text = text(in: dict) {
                throw SubscriptionErrors.map(text, kind: .geminiAgy, model: model)
            }
        }
        guard let answer = text(in: json), !answer.isEmpty else { return [] }
        return [.text(answer)]
    }

    private static func errorText(_ dict: [String: Any]) -> String? {
        if let s = dict["error"] as? String, !s.isEmpty { return s }
        if let e = dict["error"] as? [String: Any] { return e["message"] as? String ?? "error" }
        return nil
    }

    private static func text(in value: Any) -> String? {
        switch value {
        case let s as String:
            return s
        case let dict as [String: Any]:
            for key in textKeys { if let found = dict[key].flatMap({ text(in: $0) }), !found.isEmpty { return found } }
            return nil
        case let array as [Any]:
            let pieces = array.compactMap { item -> String? in
                if let d = item as? [String: Any], d["role"] as? String == "user" { return nil }
                return text(in: item)
            }
            return pieces.isEmpty ? nil : pieces.joined()
        default:
            return nil
        }
    }

    /// Failure text from stderr/stdout of a non-zero exit.
    static func failure(_ text: String, model: String) -> ReaderError {
        SubscriptionErrors.map(text, kind: .geminiAgy, model: model)
    }
}
