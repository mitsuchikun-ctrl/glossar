import Foundation
import Testing
@testable import ReaderCore

/// Sends each line after its delay; the stream ends after the last one (or never, with `hangAtEnd`).
private struct PacedTransport: StreamTransport {
    var lines: [(delay: Duration, line: String)]
    var hangAtEnd = false

    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        let lines = self.lines, hang = hangAtEnd
        let stream = AsyncThrowingStream<String, any Error> { c in
            let task = Task {
                do {
                    for item in lines {
                        try await Task.sleep(for: item.delay)
                        c.yield(item.line)
                    }
                    if hang { try await Task.sleep(for: .seconds(60)) }
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
        return (200, stream)
    }
    func data(_ request: URLRequest) async throws -> (status: Int, body: Data) { (200, Data()) }
}

private func chunk(_ field: String, _ value: String) -> String {
    let json = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": [field: value]]]])
    return "data: " + String(decoding: json, as: UTF8.self)
}

private func request(thinking: ThinkingMode = .auto, deadline: Duration? = nil) -> ModelRequest {
    var r = ModelRequest(system: "sys", turns: [ChatTurn(role: .user, text: "hi")], kind: .translate, question: "hi", quote: nil)
    r.thinking = thinking
    r.answerDeadline = deadline
    return r
}

private let local = URL(string: "http://localhost:1234/v1")!

@Suite struct LocalSpeedProviderTests {
    private func messages(_ kind: ProviderKind, _ r: ModelRequest) throws -> (body: [String: Any], messages: [[String: Any]]) {
        let body = try jsonBody(OpenAICompatibleProvider.makeRequest(baseURL: local, model: "m", request: r, kind: kind))
        return (body, try #require(body["messages"] as? [[String: Any]]))
    }

    @Test func thinkingOffPrefillsLocalModels() throws {
        let lm = try messages(.lmStudio, request(thinking: .off))
        #expect(lm.messages.last?["role"] as? String == "assistant")
        #expect(lm.messages.last?["content"] as? String == "<think>\n\n</think>\n\n")
        #expect(lm.body["think"] == nil)

        let ollama = try messages(.ollama, request(thinking: .off))
        #expect(ollama.messages.last?["content"] as? String == "<think>\n\n</think>\n\n")
        #expect(ollama.body["think"] as? Bool == false)
    }

    @Test func thinkingOffIsIgnoredOnline() throws {
        let online = try messages(.deepSeek, request(thinking: .off))
        #expect(online.messages.last?["role"] as? String == "user")
        #expect(online.body["think"] == nil)
    }

    @Test func autoThinkingSendsNoPrefill() throws {
        let auto = try messages(.lmStudio, request(thinking: .auto))
        #expect(auto.messages.count == 2)
        #expect(auto.messages.last?["role"] as? String == "user")
    }

    @Test func prefillEchoAndStrayCloseAreNotAnswerText() async throws {
        let transport = PacedTransport(lines: [
            (.zero, chunk("content", "<think>\n\n</think>\n\n")),
            (.zero, chunk("content", "</think>\n")),
            (.zero, chunk("content", "Bonjour")),
            (.zero, "data: [DONE]"),
        ])
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: local, model: "m", transport: transport)
        #expect(try await collect(p.stream(request(thinking: .off))) == "Bonjour")
    }

    @Test func deadlineThrowsTooSlowWhenOnlyThinkingArrives() async throws {
        let transport = PacedTransport(lines: [
            (.zero, chunk("reasoning_content", "Let me think")),
            (.milliseconds(10), chunk("reasoning_content", " more")),
        ], hangAtEnd: true)
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: local, model: "m", transport: transport)
        var thinking = 0
        await #expect(throws: ReaderError.tooSlow(.lmStudio)) {
            for try await e in p.stream(request(deadline: .milliseconds(1_500))) { // wide margin: stable under load
                if case .thinking = e { thinking += 1 }
                if case .text = e { Issue.record("no answer text expected") }
            }
        }
        #expect(thinking == 2)
    }

    @Test func deadlineNeverCutsAnAnswerInProgress() async throws {
        let transport = PacedTransport(lines: [
            (.zero, chunk("reasoning_content", "hmm")),
            (.milliseconds(10), chunk("content", "Hello")),
            (.milliseconds(2_500), chunk("content", " world")),
            (.zero, "data: [DONE]"),
        ])
        let p = OpenAICompatibleProvider(kind: .ollama, baseURL: local, model: "m", transport: transport)
        // Wide margins: first text at ~10 ms, deadline 1.5 s, rest after the deadline (stable under heavy load).
        let text = try await collect(p.stream(request(deadline: .milliseconds(1_500))))
        #expect(text == "Hello world")
    }
}
