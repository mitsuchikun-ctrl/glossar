import Foundation
import Testing
@testable import ReaderCore

@Suite struct RanOutWhileThinkingTests {
    @Test func openAILengthWithOnlyThinkingThrows() async {
        let body = """
        data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"length"}]}

        data: [DONE]

        """
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: URL(string: "http://localhost:1234/v1")!, model: "m",
                                         transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.ranOutWhileThinking) { _ = try await collect(p.stream(sampleRequest)) }
    }

    /// Backlog sweep 2026-12-11: the text still streams, then the answer is marked "cut short".
    @Test func openAILengthWithAnswerTextStreamsThenCutShort() async throws {
        let body = """
        data: {"choices":[{"delta":{"content":"Partial"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"length"}]}

        data: [DONE]

        """
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: URL(string: "http://localhost:1234/v1")!, model: "m",
                                         transport: FakeTransport(body: body))
        var text = ""
        await #expect(throws: ReaderError.cutShort) {
            for try await e in p.stream(sampleRequest) { if case .text(let t) = e { text += t } }
        }
        #expect(text == "Partial")
    }

    @Test func claudeMaxTokensWithOnlyThinkingThrows() async {
        let body = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(body: body))
        await #expect(throws: ReaderError.ranOutWhileThinking) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func tokenLimits() {
        #expect(ModelRequest.tokenLimit(isLocal: false, thinks: false) == 2_048)
        #expect(ModelRequest.tokenLimit(isLocal: true, thinks: false) == 8_192)
        #expect(ModelRequest.tokenLimit(isLocal: false, thinks: true) == 8_192)
        #expect(ModelRequest.tokenLimit(isLocal: true, thinks: true, attempt: 1) == 16_384)
        #expect(ModelRequest.tokenLimit(isLocal: true, thinks: true, attempt: 5) == 32_768)
    }

    @Test func messageExists() {
        #expect(ReaderError.ranOutWhileThinking.message == "The model ran out of room while thinking. Try again.")
        #expect(DemoProvider.error(forCase: "length") == .ranOutWhileThinking)
    }
}

@Suite struct DemoLanguageTests {
    func request(_ kind: RequestKind, language: AppLanguage, question: String = "", quote: String?) -> ModelRequest {
        ModelRequest(system: "Answer in \(language.promptName).", turns: [], kind: kind, question: question, quote: quote)
    }

    func hasHan(_ s: String) -> Bool { s.unicodeScalars.contains { Language.isCJK($0) } }

    @Test func askAndExplainFollowAppLanguage() {
        let q = "Lithium iron phosphate (LFP) cells cost about 20% less"
        for kind in [RequestKind.ask, .explain] {
            let zh = DemoProvider.answer(for: request(kind, language: .chinese, quote: q))
            #expect(hasHan(zh.replacingOccurrences(of: "Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs.", with: "")
                .replacingOccurrences(of: "Sodium-ion cells overtook LFP in 2025.", with: "")
                .replacingOccurrences(of: "Lithium iron phosphate (LFP) cells cost about 20% less per kilowatt-hour than nickel-cobalt-manganese (NCM) cells", with: "")))
            #expect(zh.contains("<memory>"))
            let en = DemoProvider.answer(for: request(kind, language: .english, quote: q))
            #expect(!hasHan(en))
        }
    }

    @Test func chineseAskKeepsWrongQuote() {
        let zh = DemoProvider.answer(for: request(.ask, language: .chinese, quote: nil))
        #expect(zh.contains("Sodium-ion cells overtook LFP in 2025."))
        #expect(zh.contains("演示"))
    }

    @Test func askWaitsThenThinks() async throws {
        let p = DemoProvider(chunkDelay: .milliseconds(1), askWait: .milliseconds(120))
        let start = ContinuousClock.now
        var firstEvent: Duration?
        var sawThinkingFirst = false
        for try await e in p.stream(request(.ask, language: .chinese, question: "why?", quote: nil)) {
            if firstEvent == nil {
                firstEvent = ContinuousClock.now - start
                if case .thinking = e { sawThinkingFirst = true }
            }
        }
        #expect(sawThinkingFirst)
        #expect((firstEvent ?? .zero) >= .milliseconds(120))
    }
}

@Suite struct StreamingMarkdownTests {
    @Test func holdsBackUnfinishedStructuredLine() {
        #expect(MarkdownBlocks.streamingPrefix("Intro\n- one\n- tw") == "Intro\n- one\n")
        #expect(MarkdownBlocks.streamingPrefix("Intro\n| a | b |\n| c") == "Intro\n| a | b |\n")
        #expect(MarkdownBlocks.streamingPrefix("Intro\n## Hea") == "Intro\n")
        #expect(MarkdownBlocks.streamingPrefix("1.") == "")
    }

    @Test func proseStreamsAsIs() {
        #expect(MarkdownBlocks.streamingPrefix("Intro\nSome prose being wri") == "Intro\nSome prose being wri")
        #expect(MarkdownBlocks.streamingPrefix("- one\n") == "- one\n")
        #expect(MarkdownBlocks.streamingPrefix("-10% is a drop") == "-10% is a drop")
    }

    @Test func parserHelperHidesPartialMarker() {
        #expect(!AnswerParser.streamingMarkdown("Text [[p.1: half").contains("[["))
    }
}
