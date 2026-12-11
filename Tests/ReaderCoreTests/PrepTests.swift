import Foundation
import Synchronization
import Testing
@testable import ReaderCore

private struct SpyProvider: ModelProvider {
    let calls = Counter()
    let reply: String
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        calls.bump()
        let text = reply
        return AsyncThrowingStream { c in c.yield(.text(text)); c.finish() }
    }
    func listModels() async throws -> [String] { [] }
}

private final class Counter: Sendable {
    private let value = Mutex(0)
    func bump() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

private let englishPages = [
    "Cover page. Annual report of the Lithium Corporation.",
    "Revenue grew strongly. Revenue in 2025 reached 40 billion, driven by battery cathode sales.",
    "The board approved a dividend. Governance and risk are discussed in the appendix.",
    "Cathode materials: lithium iron phosphate and nickel manganese cobalt. Cathode capacity expanded.",
]

private let chinesePages = [
    "封面：公司年度报告。",
    "磷酸铁锂电池占装车量的八成，三元电池份额下降。",
    "储能市场需求旺盛，出货量同比增长。",
    "董事会批准了股息方案。",
]

@Suite struct PageIndexTests {
    @Test func englishSearchRanksTheRightPage() {
        let index = PageIndex(pages: englishPages)
        #expect(index.search("What is the revenue in 2025?").first?.page == 1)
        #expect(index.search("cathode capacity").first?.page == 3)
        #expect(index.search("dividend").first?.page == 2)
        #expect(index.search("zebra").isEmpty)
    }

    @Test func chineseUsesBigrams() {
        let terms = PageIndex.terms("磷酸铁锂电池")
        #expect(terms == ["磷酸", "酸铁", "铁锂", "锂电", "电池"])
        let index = PageIndex(pages: chinesePages)
        #expect(index.search("磷酸铁锂").first?.page == 1)
        #expect(index.search("储能的出货量").first?.page == 2)
        #expect(index.search("股息").first?.page == 3)
    }

    @Test func mixedAndExcluding() {
        let index = PageIndex(pages: ["LFP 电池 装车量 share", "unrelated text", "装车量 grew"])
        #expect(index.search("装车量").map(\.page).sorted() == [0, 2])
        #expect(index.search("装车量", excluding: [0]).map(\.page) == [2])
        #expect(index.search("").isEmpty)
    }
}

@Suite struct PreparedContextTests {
    func input(_ prepared: PreparedDocument, question: String, quote: String = "Revenue in 2025 reached 40 billion") -> ContextInput {
        var i = ContextInput(title: "Annual report", pageNumber: 2, quote: QuoteRef(selection: quote, pageIndex: 1),
                             kind: .ask, question: question, language: .english)
        i.prepared = prepared
        return i
    }

    @Test func smallFileSendsTheSameWholeDocumentPrefixEveryTime() throws {
        let doc = PreparedDocument(pages: englishPages)
        let a = ContextBuilder(budget: 32_000).build(input(doc, question: "Why did revenue grow?")).request
        let b = ContextBuilder(budget: 32_000).build(input(doc, question: "Who approved the dividend?", quote: "dividend")).request
        let block = try #require(a.documentBlock)
        #expect(block == b.documentBlock)
        #expect(block.contains("--- p.2 ---") && block.contains("battery cathode sales"))
        #expect(a.turns.last!.text != b.turns.last!.text)
        // The user message does not repeat the document.
        #expect(!a.turns.last!.text.contains("Governance and risk"))

        // OpenAI-style: the first bytes of the system message are the document, identical across requests.
        func sysPrefix(_ r: ModelRequest) throws -> String {
            let url = try OpenAICompatibleProvider.makeRequest(baseURL: URL(string: "http://localhost:1234/v1")!, model: "m", request: r)
            let json = try #require(JSONSerialization.jsonObject(with: url.httpBody!) as? [String: Any])
            let first = try #require((json["messages"] as? [[String: String]])?.first)
            return String(try #require(first["content"]).prefix(block.count))
        }
        #expect(try sysPrefix(a) == block)
        #expect(try sysPrefix(a) == sysPrefix(b))

        // Claude: the document is its own cached system block, ahead of the rules.
        let claude = try ClaudeProvider.makeRequest(model: "m", apiKey: "k", request: a)
        let json = try #require(JSONSerialization.jsonObject(with: claude.httpBody!) as? [String: Any])
        let system = try #require(json["system"] as? [[String: Any]])
        #expect(system.count == 2)
        #expect(system[0]["text"] as? String == block)
        #expect((system[0]["cache_control"] as? [String: String])?["type"] == "ephemeral")
        #expect(system[1]["cache_control"] == nil)
    }

    @Test func noDocumentBlockForTranslateOrWhenNotPrepared() {
        let doc = PreparedDocument(pages: englishPages)
        var t = input(doc, question: "")
        t.kind = .translate
        #expect(ContextBuilder(budget: 32_000).build(t).request.documentBlock == nil)
        var none = t
        none.kind = .ask
        none.prepared = nil
        let built = ContextBuilder(budget: 32_000).build(none).request
        #expect(built.documentBlock == nil)
        #expect(built.combinedSystem == built.system)
    }

    @Test func largeFileGetsOverviewAndRelevantPagesWithinBudget() throws {
        var pages: [String] = (0..<40).map { "Filler page \($0). " + String(repeating: "General discussion of operations and staffing. ", count: 60) }
        pages[17] = "Warranty provisions: the company recorded a warranty reserve of 12.5 million. " + String(repeating: "More about warranty claims handling. ", count: 80)
        pages[29] = "Warranty reserve movements are reconciled in note 9. " + String(repeating: "Claims data. ", count: 200)
        let doc = PreparedDocument(pages: pages, overview: "A report on operations.\nKey terms: warranty reserve.")
        let budget = 12_000
        let built = ContextBuilder(budget: budget).build(input(doc, question: "How big is the warranty reserve?", quote: "warranty reserve"))
        let user = built.request.turns.last!.text
        #expect(built.request.documentBlock == nil)
        #expect(built.request.system.contains("Overview of the whole document") && built.request.system.contains("Key terms: warranty reserve."))
        #expect(!user.contains("Overview of the whole document"))
        #expect(user.contains("[p.18]") && user.contains("[p.30]"))
        #expect(built.characterCount <= budget)

        let picked = PageSelector.select(prepared: doc, query: "warranty reserve", budget: 2_500)
        #expect(picked.map(\.page).contains(17))
        #expect(picked.reduce(0) { $0 + $1.text.count } <= 2_500)
        #expect(picked.map(\.page) == picked.map(\.page).sorted())
        #expect(PageSelector.select(prepared: doc, query: "warranty", budget: 100).isEmpty)
    }

    @Test func tightBudgetKeepsQuoteAndStaysWithinBudget() {
        let pages = (0..<30).map { "Warranty page \($0). " + String(repeating: "reserve ", count: 200) }
        let doc = PreparedDocument(pages: pages, overview: "Overview text.")
        let built = ContextBuilder(budget: 4_000).build(input(doc, question: "warranty?", quote: "Warranty page 5"))
        #expect(!built.trimmed.contains(.quote))
        #expect(built.characterCount <= 4_000)
        #expect(built.request.turns.last!.text.contains("Warranty page 5"))
    }
}

@Suite struct PrepStepsTests {
    @Test func overviewSkippedForDemoProvider() async {
        let doc = PreparedDocument(pages: englishPages)
        let config = OverviewConfig(provider: DemoProvider(), language: .english, budget: 100, isLocal: true)
        let text = await DocumentPrep.makeOverview(doc: doc, title: nil, headings: [], config: config)
        #expect(text == nil)
    }

    @Test func overviewAskedOnceAndTrimmed() async {
        let spy = SpyProvider(reply: "Outline. " + String(repeating: "x", count: 3_000))
        let doc = PreparedDocument(pages: englishPages)
        let config = OverviewConfig(provider: spy, language: .english, budget: 10_000, isLocal: false)
        let text = await DocumentPrep.makeOverview(doc: doc, title: "T", headings: ["1. Intro"], config: config)
        #expect(spy.calls.count == 1)
        #expect((text?.count ?? 0) <= DocumentPrep.overviewCap + 1)
    }

    @Test func localOverviewIsLean() {
        let pages = (0..<200).map { "Page \($0) " + String(repeating: "text ", count: 100) }
        let doc = PreparedDocument(pages: pages)
        let local = DocumentPrep.overviewRequest(doc: doc, title: "T", headings: [],
                                                 config: OverviewConfig(provider: SpyProvider(reply: ""), language: .english, budget: 32_000, isLocal: true))
        #expect(local.thinking == .off && local.maxTokens <= 512)
        #expect(local.answerDeadline == ModelRequest.localAnswerDeadline)
        #expect(local.turns[0].text.count <= DocumentPrep.localSampleCap + 200)
        let online = DocumentPrep.overviewRequest(doc: doc, title: "T", headings: [],
                                                  config: OverviewConfig(provider: SpyProvider(reply: ""), language: .english, budget: 32_000, isLocal: false))
        #expect(online.thinking == .auto && online.answerDeadline == nil && online.turns[0].text.count > 10_000)
    }

    @Test func warmupNeverThrowsAndSkipsDemo() async {
        struct Failing: ModelProvider {
            func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
                AsyncThrowingStream { $0.finish(throwing: ReaderError.serverNotRunning(.lmStudio)) }
            }
            func listModels() async throws -> [String] { [] }
        }
        await ModelWarmup.run(Failing())
        let spy = SpyProvider(reply: "OK")
        await ModelWarmup.run(spy)
        #expect(spy.calls.count == 1)
        #expect(ModelWarmup.shouldWarm(.lmStudio) && ModelWarmup.shouldWarm(.ollama))
        #expect(!ModelWarmup.shouldWarm(.claude) && !ModelWarmup.shouldWarm(.openAI))
    }
}
