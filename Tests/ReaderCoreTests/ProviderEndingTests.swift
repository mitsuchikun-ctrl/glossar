import Foundation
import Testing
@testable import ReaderCore

// Backlog sweep 2026-12-11 (Worker A): how streams end, error mapping, cancellation, request shape.

/// Yields the given lines, then stays open until cancelled; records the cancellation.
final class HangingTransport: StreamTransport, @unchecked Sendable {
    // Safe: all access goes through the lock.
    private let lock = NSLock()
    private var cancelled = false
    let lines: [String]
    init(lines: [String]) { self.lines = lines }
    var wasCancelled: Bool { lock.withLock { cancelled } }

    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        let lines = self.lines
        return (200, AsyncThrowingStream { c in
            lines.forEach { c.yield($0) }
            c.onTermination = { [weak self] _ in self?.lock.withLock { self?.cancelled = true } }
        })
    }
    func data(_ request: URLRequest) async throws -> (status: Int, body: Data) { (200, Data()) }
}

@Suite struct StreamEndingTests {
    let base = URL(string: "http://localhost:1234/v1")!

    static let claudeText = """
    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half an ans"}}
    """

    @Test func claudeMaxTokensAfterTextIsCutShort() async {
        let body = Self.claudeText + """

        data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}
        data: {"type":"message_stop"}
        """
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.cutShort) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func claudeStreamWithoutMessageStopIsCutShort() async {
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(body: Self.claudeText))
        await #expect(throws: ReaderError.cutShort) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func claudeMaxTokensBeforeTextStillRanOutWhileThinking() async {
        let body = """
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}
        data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}
        data: {"type":"message_stop"}
        """
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.ranOutWhileThinking) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func openAIStreamWithoutDoneOrFinishIsCutShort() async {
        let body = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Half\"},\"finish_reason\":null}]}"
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: base, model: "m", transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.cutShort) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func openAIFinishReasonWithoutDoneIsComplete() async throws {
        let body = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Whole.\"},\"finish_reason\":\"stop\"}]}"
        let p = OpenAICompatibleProvider(kind: .ollama, baseURL: base, model: "m", transport: FakeTransport(body: body))
        #expect(try await collect(p.stream(sampleRequest)) == "Whole.")
    }

    @Test func openAILengthAfterTextIsCutShort() async {
        let body = """
        data: {"choices":[{"index":0,"delta":{"content":"Half"},"finish_reason":"length"}]}
        data: [DONE]
        """
        let p = OpenAICompatibleProvider(kind: .openAI, baseURL: base, model: "m", transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.cutShort) { _ = try await collect(p.stream(sampleRequest)) }
    }
}

@Suite struct ClaudeErrorMappingTests {
    @Test func onlyPromptTooLongIsContextTooLong() {
        #expect(ClaudeProvider.mapHTTP(status: 400, body: #"{"error":{"type":"invalid_request_error","message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#, model: "m") == .contextTooLong)
        #expect(ClaudeProvider.mapHTTP(status: 400, body: #"{"error":{"type":"invalid_request_error","message":"context_management: unknown field"}}"#, model: "m")
                == .other("context_management: unknown field"))
        #expect(ClaudeProvider.mapError(type: "invalid_request_error", message: "messages: context is empty") == .other("messages: context is empty"))
        #expect(ClaudeProvider.mapError(type: "invalid_request_error", message: "prompt is too long") == .contextTooLong)
    }

    @Test func permissionErrorIsModelAccessNotBadKey() {
        #expect(ClaudeProvider.mapError(type: "permission_error", message: "no access") == .noModelAccess)
        #expect(ClaudeProvider.mapError(type: "authentication_error", message: "invalid x-api-key") == .badAPIKey)
        #expect(ClaudeProvider.mapHTTP(status: 403, body: #"{"error":{"type":"permission_error","message":"no access"}}"#, model: "m") == .noModelAccess)
        #expect(ClaudeProvider.mapHTTP(status: 401, body: "", model: "m") == .badAPIKey)
        #expect(ReaderError.noModelAccess.suggestsSettings)
    }

    @Test func contextTooLongCopyPointsAtCharactersSent() {
        #expect(ReaderError.contextTooLong.message.contains("lower Characters sent"))
        #expect(ReaderError.cutShort.message == "Answer was cut short.")
    }
}

@Suite struct StreamCancellationTests {
    @Test func cancellingTheConsumerCancelsTheClaudeRequest() async throws {
        let transport = HangingTransport(lines: [
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#,
        ])
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: transport)
        try await expectCancels(p, transport)
    }

    @Test func cancellingTheConsumerCancelsTheOpenAIRequest() async throws {
        let transport = HangingTransport(lines: [#"data: {"choices":[{"index":0,"delta":{"content":"Hi"},"finish_reason":null}]}"#])
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: URL(string: "http://localhost:1234/v1")!, model: "m", transport: transport)
        try await expectCancels(p, transport)
    }

    private func expectCancels(_ provider: any ModelProvider, _ transport: HangingTransport) async throws {
        let (firstText, signal) = AsyncStream<Void>.makeStream()
        let consumer = Task {
            for try await event in provider.stream(sampleRequest) {
                if case .text = event { signal.yield() }
            }
        }
        var it = firstText.makeAsyncIterator()
        _ = await it.next()
        consumer.cancel()
        _ = await consumer.result
        for _ in 0..<200 where !transport.wasCancelled { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transport.wasCancelled)
    }
}

@Suite struct OpenAIRequestShapeTests {
    @Test func headersAndBody() throws {
        let request = ModelRequest(system: "sys", turns: [ChatTurn(role: .user, text: "q1"), ChatTurn(role: .assistant, text: "a1"),
                                                         ChatTurn(role: .user, text: "q2")],
                                   kind: .ask, question: "q2", quote: nil)
        let r = try OpenAICompatibleProvider.makeRequest(baseURL: URL(string: "https://api.openai.com/v1")!, model: "gpt-x",
                                                         request: request, apiKey: "sk-test", kind: .openAI)
        #expect(r.httpMethod == "POST")
        #expect(r.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(r.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(r.value(forHTTPHeaderField: "authorization") == "Bearer sk-test")
        let body = try jsonBody(r)
        #expect(body["model"] as? String == "gpt-x")
        #expect(body["stream"] as? Bool == true)
        #expect(body["max_tokens"] as? Int == request.maxTokens)
        #expect(body["think"] == nil)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] ?? "" } == ["system", "user", "assistant", "user"])
        #expect(messages.last?["content"] == "q2")
    }
}

@Suite struct LocalProbeTests {
    @Test func loopbackAddresses() {
        #expect(ModelDiscovery.isLoopback("http://localhost:1234/v1"))
        #expect(ModelDiscovery.isLoopback("http://127.0.0.1:11434/v1"))
        #expect(ModelDiscovery.isLoopback("http://[::1]:11434/v1"))
        #expect(!ModelDiscovery.isLoopback("http://box.lan:1234/v1"))
        #expect(!ModelDiscovery.isLoopback("http://192.168.1.5:11434/v1"))
        #expect(!ModelDiscovery.isLoopback("http://localhost.evil.com/v1"))
        #expect(!ModelDiscovery.isLoopback("not a url"))
    }

    @Test func savedLANAddressIsNeverProbed() async {
        let t = RoutedTransport(["/api/tags": (200, "{\"models\":[{\"name\":\"q\"}]}")])
        let state = await ModelDiscovery.detectLocal(.ollama, baseURL: "http://box.lan:11434/v1", appRunning: false, transport: t)
        #expect(state == .notRunning)
        #expect(t.requests.isEmpty)
    }
}
