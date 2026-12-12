import Foundation
import Testing
@testable import ReaderCore

struct FakeSource: QuoteTextSource {
    var pages: [String]
    var pageCount: Int { get async { pages.count } }
    func pageText(_ index: Int) async -> String? { pages.indices.contains(index) ? pages[index] : nil }
}

@Suite struct QuoteVerifierTests {
    let d1 = DocumentHandle(1), d2 = DocumentHandle(2)
    let pages = ["Cover page.", "Global EV battery installations reached\n1,187 GWh in 2025, up 31% from the year\u{00AD} before.",
                 "Lithium iron phos-\nphate cells cost about 20% less. The e\u{FB03}cient pack."]

    func verify(_ raw: String, sources: [DocumentHandle: any QuoteTextSource]? = nil) async -> ParsedAnswer {
        await QuoteVerifier.verify(AnswerParser.parse(raw, isComplete: true), current: d1, sources: sources ?? [d1: FakeSource(pages: pages)])
    }
    func match(_ a: ParsedAnswer) -> QuoteMatch? { a.verifiedMatches.first }

    @Test func exactQuoteOnWrittenPage() async {
        let a = await verify("[[p.2: installations reached 1,187 GWh in 2025]]")
        let m = try! #require(match(a))
        #expect(m.pageIndex == 1 && m.document == d1)
        let range = NSRange(location: m.location, length: m.length)
        #expect((pages[1] as NSString).substring(with: range).hasPrefix("installations reached"))
        #expect((pages[1] as NSString).substring(with: range).hasSuffix("in 2025"))
    }

    @Test func toleratesWhitespaceHyphensLigaturesAndQuoteStyles() async {
        #expect(match(await verify("[[p.3: Lithium iron phosphate cells cost about 20% less]]"))?.pageIndex == 2)
        #expect(match(await verify("[[p.3: The efficient pack]]"))?.pageIndex == 2)
        #expect(match(await verify("[[p.3: “LITHIUM  IRON phos-phate”]]"))?.pageIndex == 2)
        #expect(match(await verify("[[p.2: up 31% from the year before]]"))?.pageIndex == 1)
    }

    @Test func fullWidthFormsMatch() async {
        let src = FakeSource(pages: ["2025年，中国动力电池装车量达到 702 GWh，同比增长 38%。", "ＬＦＰ　占比８１％"])
        let a = await verify("[[p.1: 2025年，中国动力电池装车量达到702GWh，同比增长38%]] [[p.2: LFP 占比81%]]", sources: [d1: src])
        #expect(a.verifiedMatches.map(\.pageIndex) == [0, 1])
    }

    @Test func wrongPageNumberStillFindsRealPage() async {
        let m = match(await verify("[[p.1: installations reached 1,187 GWh]]"))
        #expect(m?.pageIndex == 1)
        let far = match(await verify("[[p.3: Cover page]]"))
        #expect(far?.pageIndex == 0)
        let noPage = match(await verify("[[cells cost about 20% less]]"))
        #expect(noPage?.pageIndex == 2)
    }

    @Test func inventedQuoteStaysUnverified() async {
        let a = await verify("[[p.2: Sodium-ion cells overtook LFP in 2025.]] [[p.9: installations reached 9,999 GWh]]")
        #expect(a.verifiedMatches.isEmpty)
        #expect(a.markdown().contains("[") == false)
    }

    @Test func tooShortQuoteIsNotVerified() async {
        #expect(match(await verify("[[p.2: 31]]")) == nil)
    }

    @Test func otherDocumentUsesItsOwnSource() async {
        let other = FakeSource(pages: ["CABIA Nov installs were 76.5 GWh."])
        let a = await verify("[[D2 p.1: Nov installs were 76.5 GWh]] [[p.1: Nov installs were 76.5 GWh]]",
                             sources: [d1: FakeSource(pages: pages), d2: other])
        #expect(a.segments.count == 3) // two quotes and the text between them
        #expect(a.verifiedMatches.map(\.document) == [d2])
        #expect(a.markdown().contains("(D2 p.1)"))
    }

    @Test func closedTabMeansUnverified() async {
        let a = await verify("[[D5 p.1: Nov installs were 76.5 GWh]]")
        #expect(a.verifiedMatches.isEmpty)
        #expect(a.markdown().contains("(D5 p.1)"))
    }

    @Test func ellipsisJoinsTwoPartsInOrder() async {
        #expect(match(await verify("[[p.2: Global EV battery installations … up 31% from the year before]]")) != nil)
        #expect(match(await verify("[[p.2: up 31% from the year … Global EV battery installations]]")) == nil)
    }

    @Test func markdownUsesRealPage() async {
        let a = await verify("[[p.1: installations reached 1,187 GWh]]")
        #expect(a.markdown() == "[\u{201C}installations reached 1,187 GWh\u{201D} (p.2)](aireader-quote:0)")
    }

    @Test func pageOrderGoesOutwardFromWrittenPage() {
        #expect(QuoteVerifier.pageOrder(start: 2, count: 6) == [2, 3, 1, 4, 0, 5])
        #expect(QuoteVerifier.pageOrder(start: 0, count: 3) == [0, 1, 2])
    }
}

@Suite struct DemoAnswerTests {
    var sample: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Sample.pdf")
    }

    func request(_ kind: RequestKind, quote: String?, question: String = "", chinese: Bool) -> ModelRequest {
        let system = Prompts.system(kind: kind, language: chinese ? .chinese : .english, translateTo: chinese ? .chinese : .english, rules: .full)
        return ModelRequest(system: system, turns: [], kind: kind, question: question, quote: quote)
    }

    @Test(arguments: [true, false])
    func demoQuotesVerifyAgainstSamplePDF(chinese: Bool) async throws {
        let index = DocumentTextIndex(url: sample)
        try #require(await index.pageCount == 2)
        let cases: [(RequestKind, String?)] = [(.explain, "seven to nine hours"), (.explain, "Deep sleep"), (.explain, "深度睡眠"), (.ask, nil)]
        for (kind, quote) in cases {
            let raw = DemoProvider.answer(for: request(kind, quote: quote, chinese: chinese))
            let parsed = AnswerParser.parse(raw, isComplete: true)
            let all = parsed.segments.filter { if case .quote = $0 { true } else { false } }
            #expect(!all.isEmpty && !parsed.memory.isEmpty)
            let verified = await QuoteVerifier.verify(parsed, current: DocumentHandle(1), sources: [DocumentHandle(1): index])
            if kind == .ask {
                #expect(all.count == 2 && verified.verifiedMatches.count == 1, "ask: one right quote, one deliberately wrong")
            } else {
                #expect(verified.verifiedMatches.count == all.count, "every explain quote exists in Sample.pdf")
            }
            #expect(!raw.contains("<memory>") || AnswerParser.parse(raw, isComplete: true).segments.allSatisfy {
                if case .text(let t) = $0 { !t.contains("memory>") } else { true }
            })
        }
    }

    @Test func translateDemoIsOnlyTheTranslation() {
        let raw = DemoProvider.answer(for: request(.translate, quote: "about seven to nine hours of sleep each night", chinese: true))
        #expect(!raw.contains("[[") && !raw.contains("<memory>"))
    }

    @Test func thinkingPhase() {
        let ask = DemoProvider.thinking(for: request(.ask, quote: nil, question: "what is REM?", chinese: false))
        let long = DemoProvider.thinking(for: request(.ask, quote: nil, question: "/think what is REM?", chinese: false))
        #expect(!ask.pieces.isEmpty && long.pieces.count > ask.pieces.count)
        #expect(DemoProvider.thinking(for: request(.translate, quote: "x", chinese: false)).pieces.isEmpty)
    }
}

@Suite struct PromptTests {
    func system(_ kind: RequestKind, _ rules: AnswerRuleStyle, _ lang: AppLanguage = .english) -> String {
        Prompts.system(kind: kind, language: lang, translateTo: TranslationLanguage(lang.other), rules: rules)
    }

    @Test func fullRulesHaveAllTenAndTheMarkup() {
        let s = system(.ask, .full)
        for n in 1...10 { #expect(s.contains("\n\(n). ")) }
        #expect(s.contains("Answer first") && s.contains("Exact numbers") && s.contains("Do not repeat"))
        #expect(s.contains("[[p.12: exact words]]") && s.contains("[[D2 p.3: exact words]]"))
        #expect(s.contains("<memory>") && s.contains("</memory>") && s.contains("At most 3 lines"))
        #expect(s.contains("Answer in English") && s.contains("explicitly asks for another language"))
    }

    @Test func shortRulesAreShorterButStillCarryTheMarkup() {
        let full = system(.ask, .full), short = system(.ask, .short)
        #expect(short.count < full.count * 6 / 10)
        #expect(short.contains("[[p.12: exact words]]") && short.contains("[[D2 p.3") && short.contains("<memory>"))
        #expect(short.contains("answer first") || short.contains("Answer first") || short.contains("Rules: answer first"))
        #expect(short.contains("Simplified Chinese") == false && system(.explain, .short, .chinese).contains("Simplified Chinese"))
    }

    @Test func translateIsTranslationOnly() {
        let s = system(.translate, .full, .chinese)
        #expect(s.contains("into English") && s.contains("names another target language"))
        #expect(!s.contains("<memory>>") && !s.contains("[[p."))
        #expect(s.contains("translation only"))
    }
}
