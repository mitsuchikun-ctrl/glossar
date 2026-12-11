import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ReaderCore

// MARK: Helpers

/// Lines stacked from the top, 14 pt apart; `gap` before a line adds a blank space above it.
private func makeLines(_ items: [(text: String, gap: CGFloat, height: CGFloat)], width: CGFloat = 400) -> [TextLine] {
    var y: CGFloat = 700
    var location = 0
    return items.map { item in
        y -= item.height + item.gap
        defer { location += item.text.utf16.count + 1 }
        return TextLine(text: item.text, range: NSRange(location: location, length: item.text.utf16.count),
                        bounds: CGRect(x: 72, y: y, width: width, height: item.height))
    }
}

private func para(_ n: Int, _ text: String, page: Int = 0, kind: PageParagraph.Kind = .text) -> PageParagraph {
    PageParagraph(id: "p\(page)-\(n)", pageIndex: page, kind: kind, text: text, bounds: .zero, range: nil)
}

/// Answers every numbered paragraph as "[n] T:<text>", records each request, and can be slowed down or fail.
private final class FakeProvider: ModelProvider, Sendable {
    private let log = Mutex<[ModelRequest]>([])
    private let running = Mutex<(now: Int, max: Int)>((0, 0))
    let delay: Duration
    let skip: Set<Int>
    let failure: ReaderError?

    init(delay: Duration = .milliseconds(0), skip: Set<Int> = [], failure: ReaderError? = nil) {
        self.delay = delay
        self.skip = skip
        self.failure = failure
    }

    var requests: [String] { log.withLock { $0.map { $0.turns.last?.text ?? "" } } }
    var fullRequests: [ModelRequest] { log.withLock { $0 } }
    var maxConcurrent: Int { running.withLock { $0.max } }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let user = request.turns.last?.text ?? ""
        log.withLock { $0.append(request) }
        let delay = delay, skip = skip, failure = failure
        return AsyncThrowingStream { continuation in
            let task = Task {
                running.withLock { $0.now += 1; $0.max = max($0.max, $0.now) }
                defer { running.withLock { $0.now -= 1 } }
                do { try await Task.sleep(for: delay) } catch { continuation.finish(throwing: error); return }
                if let failure { continuation.finish(throwing: failure); return }
                var out: [String] = []
                for block in user.components(separatedBy: "\n\n") {
                    guard let close = block.firstIndex(of: "]"), let n = Int(block[block.index(after: block.startIndex)..<close]) else { continue }
                    if skip.contains(n) { continue }
                    out.append("[\(n)] T:" + block[block.index(after: close)...].trimmingCharacters(in: .whitespaces))
                }
                continuation.yield(.text(out.joined(separator: "\n")))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [String] { [] }
}

/// Polls until `condition` holds; records a failure after `timeout` instead of hanging (a broken pager fails fast).
private func waitUntil(_ what: String, timeout: Duration = .seconds(5), _ condition: () async -> Bool) async {
    let end = ContinuousClock.now + timeout
    while ContinuousClock.now < end {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Timed out waiting for \(what)")
}

private func pager(_ provider: FakeProvider, local: Bool = true, budget: Int = 12_000) -> TranslationPager {
    TranslationPager(config: TranslationPagerConfig(provider: provider, target: .chinese, glossary: "lithium: 锂",
                                                    budget: budget, isLocal: local))
}

// MARK: Paragraph extraction

@Suite struct ParagraphExtractionTests {
    @Test func englishLinesMergeIntoParagraphsAndHeadingStays() {
        let lines = makeLines([
            ("1. Market overview", 0, 18),
            ("Lithium demand grew strongly in 2025, driven by", 8, 12),
            ("battery cathode sales and energy storage orders.", 0, 12),
            ("Prices fell for the third year in a row, which", 10, 12),
            ("pressed margins across the supply chain.", 0, 12),
        ])
        let result = ParagraphMerger.merge(lines: lines, pageIndex: 2)
        #expect(result.map(\.kind) == [.heading, .text, .text])
        #expect(result[0].text == "1. Market overview")
        #expect(result[1].text == "Lithium demand grew strongly in 2025, driven by battery cathode sales and energy storage orders.")
        #expect(result.map(\.id) == ["p2-0", "p2-1", "p2-2"])
        #expect(result[1].range == NSRange(location: lines[1].range.location, length: lines[1].range.length + 1 + lines[2].range.length))
    }

    @Test func hyphenatedWordIsJoined() {
        let lines = makeLines([("The cathode capacity ex-", 0, 12), ("panded again this year.", 0, 12)])
        #expect(ParagraphMerger.merge(lines: lines, pageIndex: 0).first?.text == "The cathode capacity expanded again this year.")
    }

    @Test func chineseLinesJoinWithoutSpaces() {
        let lines = makeLines([
            ("第一章 行业概况", 0, 18),
            ("磷酸铁锂电池占装车量的八成，三元电池份额", 8, 12),
            ("继续下降。储能市场需求旺盛。", 0, 12),
            ("董事会批准了股息方案，将于下月支付。", 10, 12),
        ])
        let result = ParagraphMerger.merge(lines: lines, pageIndex: 0)
        #expect(result.map(\.kind) == [.heading, .text, .text])
        #expect(result[1].text == "磷酸铁锂电池占装车量的八成，三元电池份额继续下降。储能市场需求旺盛。")
        #expect(!result[1].text.contains(" "))
    }

    @Test func bulletStartsANewParagraph() {
        let lines = makeLines([("Key points of the report:", 0, 12), ("• Revenue grew by 40 percent in the year.", 0, 12), ("• Margins fell for the third year.", 0, 12)])
        #expect(ParagraphMerger.merge(lines: lines, pageIndex: 0).count == 3)
    }

    @Test func numberHeavyShortLinesBecomeAFigure() {
        var items: [(text: String, gap: CGFloat, height: CGFloat)] = [("Table 1 shows the monthly volumes in detail below.", 0, 12)]
        for n in 0..<6 { items.append(("\(2020 + n)  \(100 + n * 7)", n == 0 ? 12 : 0, 12)) }
        items.append(("The figures are in GWh and come from the association.", 12, 12))
        let result = ParagraphMerger.merge(lines: makeLines(items), pageIndex: 1)
        #expect(result.map(\.kind) == [.text, .figure, .text])
        #expect(result[1].text.isEmpty && result[1].range == nil)
    }

    @Test func blankLinesAreDropped() {
        #expect(ParagraphMerger.merge(lines: makeLines([("   ", 0, 12)]), pageIndex: 0).isEmpty)
    }
}

// MARK: Prompt format

@Suite struct TranslationFormatTests {
    @Test func parsesNumberedAnswerAndMultilineEntries() {
        let paras = [para(0, "a"), para(1, "b"), para(2, "c")]
        let out = TranslationFormat.parse("[1] 甲\n[2] 乙第一行\n乙第二行\n\n[3] 丙", for: paras)
        #expect(out == ["p0-0": "甲", "p0-1": "乙第一行 乙第二行", "p0-2": "丙"])
    }

    @Test func singleParagraphWithoutNumberIsAccepted() {
        #expect(TranslationFormat.parse("  你好  ", for: [para(0, "Hello")]) == ["p0-0": "你好"])
        #expect(TranslationFormat.parse("你好", for: [para(0, "a"), para(1, "b")]).isEmpty)
    }

    @Test func userTextIsNumberedAndSystemCarriesGlossary() {
        #expect(TranslationFormat.user([para(0, "One"), para(1, "Two")]) == "[1] One\n\n[2] Two")
        let system = TranslationFormat.system(target: .chinese, glossary: "cathode: 正极")
        #expect(system.contains("Simplified Chinese") && system.contains("cathode: 正极"))
        #expect(!TranslationFormat.system(target: .english, glossary: nil).contains("Key terms"))
    }

    @Test func lookAheadStopsAtTheLastPage() {
        #expect(TranslationPlan.lookAhead(after: 3, pageCount: 10, count: 2) == [4, 5])
        #expect(TranslationPlan.lookAhead(after: 8, pageCount: 10, count: 2) == [9])
        #expect(TranslationPlan.lookAhead(after: 9, pageCount: 10, count: 2).isEmpty)
    }
}

// MARK: Pager

@Suite(.timeLimit(.minutes(1))) struct TranslationPagerTests {
    @Test func translatesAPageAndCachesIt() async throws {
        let provider = FakeProvider()
        let pager = pager(provider)
        let paras = [para(0, "Hello", kind: .heading), para(1, "World"), para(2, "", kind: .figure)]
        let first = try await pager.translate(page: 0, paragraphs: paras)
        #expect(first == ["p0-0": "T:Hello", "p0-1": "T:World"])
        let second = try await pager.translate(page: 0, paragraphs: paras)
        #expect(second == first)
        #expect(provider.requests.count == 1)
        #expect(await pager.cached(page: 0) == first)
        #expect(await pager.cached(page: 1) == nil)
    }

    @Test func skippedParagraphIsRetriedAlone() async throws {
        let provider = FakeProvider(skip: [2])
        let pager = pager(provider)
        let paras = [para(0, "One"), para(1, "Two")]
        let partial = try await pager.translate(page: 0, paragraphs: paras)
        #expect(partial.keys.sorted() == ["p0-0"])
        #expect(provider.requests.count == 1)
        let again = try await pager.translate(page: 0, paragraphs: paras)
        #expect(provider.requests.count == 2)
        #expect(provider.requests[1] == "[1] Two") // only the missing paragraph is asked again
        #expect(again.keys.sorted() == ["p0-0", "p0-1"])
    }

    @Test func visiblePageFirstThenLookAheadInOrder() async throws {
        let provider = FakeProvider(delay: .milliseconds(40))
        let pager = pager(provider, local: true)
        let pages = (3...5).reduce(into: [Int: [PageParagraph]]()) { $0[$1] = [para(0, "page\($1)", page: $1)] }
        let visible = Task { try await pager.translate(page: 3, paragraphs: pages[3]!) }
        await waitUntil("a running page") { await !pager.inflightPages().isEmpty }
        await pager.prefetch([5: pages[5]!, 4: pages[4]!])
        _ = try await visible.value
        await waitUntil("page 5 cached") { await pager.cached(page: 5) != nil }
        #expect(provider.requests == ["[1] page3", "[1] page4", "[1] page5"])
        #expect(provider.maxConcurrent == 1)
    }

    @Test func cancelAllStopsRunningWorkAndKeepsCacheClean() async throws {
        let provider = FakeProvider(delay: .seconds(5))
        let pager = pager(provider)
        let work = Task { try await pager.translate(page: 0, paragraphs: [para(0, "Slow")]) }
        await waitUntil("a running page") { await !pager.inflightPages().isEmpty }
        await pager.cancelAll()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(await pager.cached(page: 0) == nil)
        #expect(await pager.inflightPages().isEmpty)
    }

    @Test func cancellingTheCallerCancelsTheRequest() async throws {
        let provider = FakeProvider(delay: .seconds(5))
        let pager = pager(provider, local: false)
        let work = Task { try await pager.translate(page: 0, paragraphs: [para(0, "Slow")]) }
        await waitUntil("a running page") { await !pager.inflightPages().isEmpty }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(await pager.cached(page: 0) == nil)
    }

    @Test func longPagesAreSplitIntoRequestsWithinTheBudget() async throws {
        let provider = FakeProvider()
        let pager = pager(provider, budget: 3_000) // 1,200 characters per request
        let paras = (0..<6).map { para($0, String(repeating: "word ", count: 80)) } // 400 characters each
        let result = try await pager.translate(page: 0, paragraphs: paras)
        #expect(result.count == 6)
        #expect(provider.requests.count == 2)
    }

    @Test func demoProviderGetsMadeUpTranslations() async throws {
        let pager = TranslationPager(config: TranslationPagerConfig(provider: DemoProvider(), target: .chinese, budget: 12_000, isLocal: true))
        let result = try await pager.translate(page: 0, paragraphs: [para(0, "Hello there, this is a paragraph of the report.")])
        #expect(result["p0-0"]?.hasPrefix("示例译文") == true)
    }
}

// MARK: Pager robustness and text scale

@Suite(.timeLimit(.minutes(1))) struct PagerRobustnessTests {
    private func waitUntilRunning(_ pager: TranslationPager, page: Int) async {
        for _ in 0..<200 {
            if await pager.inflightPages().contains(page) { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func waiterRestartsWhenTheSharedTaskWasCancelledByItsStarter() async throws {
        let provider = FakeProvider(delay: .milliseconds(150))
        let p = pager(provider)
        let paragraphs = [para(1, "Cathode demand rose."), para(2, "Prices fell again.")]
        let starter = Task { try await p.translate(page: 0, paragraphs: paragraphs) }
        await waitUntilRunning(p, page: 0)
        let waiter = Task { try await p.translate(page: 0, paragraphs: paragraphs) }
        try await Task.sleep(for: .milliseconds(30))
        starter.cancel()
        let result = try await waiter.value // not cancelled itself: must finish, not fail
        #expect(result["p0-1"] == "T:Cathode demand rose.")
        #expect(result["p0-2"] == "T:Prices fell again.")
        // Bookkeeping is cleared just after the result is handed back; allow it a moment, but it must clear.
        for _ in 0..<100 where await !p.inflightPages().isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await p.inflightPages().isEmpty)
    }

    @Test func cancelledCallerStillThrows() async {
        let p = pager(FakeProvider(delay: .milliseconds(150)), local: false)
        let task = Task { try await p.translate(page: 0, paragraphs: [para(1, "Some text here.")]) }
        await waitUntilRunning(p, page: 0)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func oldDrainLoopDoesNotClearTheNewOnesHandle() async throws {
        let provider = FakeProvider(delay: .milliseconds(80))
        let p = pager(provider)
        await p.prefetch([0: [para(1, "First page text.", page: 0)]])
        try await Task.sleep(for: .milliseconds(20))
        await p.cancelAll()
        // A second loop starts while the first one is still unwinding.
        await p.prefetch([1: [para(1, "Second page text.", page: 1)]])
        await p.prefetch([2: [para(1, "Third page text.", page: 2)]]) // must replace the queue, not start a third loop
        try await Task.sleep(for: .milliseconds(600))
        #expect(await p.cached(page: 2)?["p2-1"] == "T:Third page text.")
        #expect(provider.maxConcurrent == 1)
    }
}

// MARK: Local speed (one request at a time, no thinking, no wasted work)

@Suite(.timeLimit(.minutes(1))) struct LocalTranslationTests {
    private func waitFor(_ condition: () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func localRunsOneRequestAtATimeVisiblePagesFirst() async throws {
        let provider = FakeProvider(delay: .milliseconds(40))
        let p = pager(provider, local: true)
        await p.prefetch([9: [para(0, "ahead", page: 9)]])
        try await Task.sleep(for: .milliseconds(10)) // the look-ahead page holds the turn
        async let a = p.translate(page: 5, paragraphs: [para(0, "five", page: 5)])
        async let b = p.translate(page: 2, paragraphs: [para(0, "two", page: 2)])
        _ = try await (a, b)
        #expect(provider.maxConcurrent == 1)
        #expect(provider.requests.first == "[1] ahead")
        #expect(Array(provider.requests.dropFirst()) == ["[1] two", "[1] five"])
    }

    @Test func localRequestsSkipThinkingWithDeadlineAndSmallLimit() async throws {
        let provider = FakeProvider()
        let p = pager(provider, local: true)
        _ = try await p.translate(page: 0, paragraphs: [para(0, "Short paragraph.")])
        let request = try #require(provider.fullRequests.first)
        #expect(request.thinking == .off)
        #expect(request.answerDeadline == ModelRequest.localAnswerDeadline)
        #expect(request.maxTokens == 512)
        let long = (0..<3).map { para($0, String(repeating: "word ", count: 90)) } // 1,350 chars: one chunk
        #expect(TranslationPager.localMaxTokens(for: long) == 2_700)
        #expect(TranslationPager.localMaxTokens(for: long + long) == ModelRequest.shortAnswerMaxTokens * 2)
        #expect(TranslationPagerConfig(provider: provider, target: .chinese, budget: 12_000, isLocal: true).lookAhead == 1)
    }

    @Test func localChunksAreSmall() async throws {
        let provider = FakeProvider()
        let p = pager(provider, local: true, budget: 12_000)
        let paras = (0..<6).map { para($0, String(repeating: "word ", count: 80)) } // 400 characters each
        _ = try await p.translate(page: 0, paragraphs: paras)
        #expect(provider.requests.count == 2) // 3 paragraphs (1,200 chars) per request
    }

    @Test func localDoesNotRetryWhenItRanOutWhileThinking() async {
        let provider = FakeProvider(failure: .ranOutWhileThinking)
        let p = pager(provider, local: true)
        await #expect(throws: ReaderError.ranOutWhileThinking) {
            try await p.translate(page: 0, paragraphs: [para(0, "Hello")])
        }
        #expect(provider.requests.count == 1)
    }

    @Test func localTooSlowIsShown() async {
        let p = pager(FakeProvider(failure: .tooSlow(.lmStudio)), local: true)
        await #expect(throws: ReaderError.tooSlow(.lmStudio)) {
            try await p.translate(page: 0, paragraphs: [para(0, "Hello")])
        }
    }

    @Test func scrollingAwayDoesNotCancelAStartedLocalRequest() async throws {
        let provider = FakeProvider(delay: .milliseconds(120))
        let p = pager(provider, local: true)
        let paras = [para(0, "Started text.")]
        let work = Task { try await p.translate(page: 0, paragraphs: paras) }
        await waitFor { await p.inflightPages().contains(0) }
        try await Task.sleep(for: .milliseconds(20))
        work.cancel()
        await waitFor { await p.cached(page: 0) != nil }
        #expect(await p.cached(page: 0) == ["p0-0": "T:Started text."])
        _ = try await p.translate(page: 0, paragraphs: paras)
        #expect(provider.requests.count == 1) // never redone
    }

    @Test func waitingLocalPageIsDroppedWhenItScrollsAway() async throws {
        let provider = FakeProvider(delay: .milliseconds(120))
        let p = pager(provider, local: true)
        let running = Task { try await p.translate(page: 0, paragraphs: [para(0, "First.", page: 0)]) }
        await waitFor { await p.inflightPages().contains(0) }
        let waiting = Task { try await p.translate(page: 1, paragraphs: [para(0, "Second.", page: 1)]) }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        _ = try await running.value
        #expect(provider.requests == ["[1] First."])
    }

    @Test func glossaryIsFixedAfterTheFirstRequest() async throws {
        let provider = FakeProvider()
        let p = pager(provider, local: true)
        _ = try await p.translate(page: 0, paragraphs: [para(0, "One")])
        await p.setGlossary("cathode: 正极")
        _ = try await p.translate(page: 1, paragraphs: [para(0, "Two", page: 1)])
        let systems = provider.fullRequests.map(\.system)
        #expect(systems.count == 2 && systems[0] == systems[1])
        #expect(!systems[1].contains("cathode"))
    }

    @Test func onlineKeepsParallelPagesRetriesAndLimits() async throws {
        let provider = FakeProvider(delay: .milliseconds(60))
        let p = pager(provider, local: false)
        async let a = p.translate(page: 0, paragraphs: [para(0, "zero", page: 0)])
        async let b = p.translate(page: 1, paragraphs: [para(0, "one", page: 1)])
        _ = try await (a, b)
        #expect(provider.maxConcurrent == 2)
        let request = try #require(provider.fullRequests.first)
        #expect(request.maxTokens == ModelRequest.defaultMaxTokens && request.answerDeadline == nil && request.thinking == .off)
        #expect(TranslationPagerConfig(provider: provider, target: .chinese, budget: 12_000, isLocal: false).lookAhead == 2)

        let failing = FakeProvider(failure: .ranOutWhileThinking)
        await #expect(throws: ReaderError.ranOutWhileThinking) {
            try await pager(failing, local: false).translate(page: 0, paragraphs: [para(0, "Hello")])
        }
        #expect(failing.fullRequests.map(\.maxTokens) == [2_048, 4_096, 8_192])
    }
}

@Suite struct TextScaleTests {
    @Test func clampsToRange() {
        #expect(TextScale.clamp(0.1) == 0.8)
        #expect(TextScale.clamp(5) == 1.6)
        #expect(TextScale.clamp(.nan) == 1.0)
    }

    @Test func steppingStopsAtTheEndsWithoutDrift() {
        var v = TextScale.normal
        for _ in 0..<20 { v = TextScale.stepped(v, by: 1) }
        #expect(v == 1.6)
        for _ in 0..<20 { v = TextScale.stepped(v, by: -1) }
        #expect(v == 0.8)
        #expect(TextScale.stepped(1.0, by: 1) == 1.1)
        #expect(TextScale.stepped(TextScale.stepped(1.0, by: 1), by: 1) == 1.2)
    }
}

// MARK: Same-language paragraphs and CJK spacing

@Suite struct SameLanguageTests {
    @Test func sameLanguageNeedsNoTranslation() {
        #expect(!AppLanguage.chinese.needsTranslation("3. 中国市场装车量"))
        #expect(AppLanguage.chinese.needsTranslation("1. Market size and growth"))
        #expect(!AppLanguage.english.needsTranslation("Market size and growth"))
        #expect(AppLanguage.english.needsTranslation("中国动力电池装车量"))
    }

    @Test func tidiesSpacesAroundChinesePunctuation() {
        let raw = "2025 年， 中国动力电池装车量达到 702 GWh， 同比增长 38%。 磷酸铁锂 电池"
        #expect(ParagraphMerger.tidyCJKSpacing(raw) == "2025 年，中国动力电池装车量达到 702 GWh，同比增长 38%。磷酸铁锂电池")
        #expect(ParagraphMerger.tidyCJKSpacing("LFP vs NCM cells") == "LFP vs NCM cells")
    }
}

@Suite struct LeadingTests {
    /// Loose leading (6 pt on 12 pt text) keeps one paragraph together; a 20 pt gap still splits.
    @Test func looseLeadingStaysOneParagraph() {
        let lines = makeLines([
            ("2025年，中国动力电池装车量达到 702 GWh，同比增长 38%。", 0, 12),
            ("磷酸铁锂电池占装车量的 81%，三元电池占 19%。宁德时代与", 6, 12),
            ("比亚迪合计市场份额约为 67%，行业集", 6, 12),
            ("中度继续提高。", 6, 12),
            ("下一段从这里开始，内容与上一段无关。", 20, 12),
        ])
        let result = ParagraphMerger.merge(lines: lines, pageIndex: 0)
        #expect(result.count == 2)
        #expect(result.first?.text.hasSuffix("行业集中度继续提高。") == true)
    }
}

// MARK: Stage 4: live paragraphs and per-language cache

/// Streams "[n] T:<text>" one paragraph at a time; holds before the last one until `release()`.
private final class GatedProvider: ModelProvider, Sendable {
    private let log = Mutex<[ModelRequest]>([])
    private let released = Mutex(false)

    var requests: [ModelRequest] { log.withLock { $0 } }

    func release() {
        released.withLock { $0 = true }
    }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let user = request.turns.last?.text ?? ""
        log.withLock { $0.append(request) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                let blocks = user.components(separatedBy: "\n\n")
                for (i, block) in blocks.enumerated() {
                    guard let close = block.firstIndex(of: "]") else { continue }
                    if i == blocks.count - 1 {
                        // Held until `release()`, but never longer than 5 s: a test that forgets to release fails, not hangs.
                        for _ in 0..<1_000 where !self.released.withLock({ $0 }) {
                            try? await Task.sleep(for: .milliseconds(5))
                        }
                    }
                    let prefix = i == 0 ? "" : "\n"
                    continuation.yield(.text(prefix + String(block[...close]) + " T:" + block[block.index(after: close)...].trimmingCharacters(in: .whitespaces)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [String] { [] }
}

@Suite(.timeLimit(.minutes(1))) struct LiveParagraphTests {
    @Test func paragraphsArriveBeforeTheStreamEnds() async throws {
        let provider = GatedProvider()
        let p = TranslationPager(config: TranslationPagerConfig(provider: provider, target: .chinese, budget: 12_000, isLocal: true))
        let paras = [para(0, "One."), para(1, "Two."), para(2, "Three.")]
        let work = Task { try await p.translate(page: 0, paragraphs: paras) }
        var seen: [String: String] = [:]
        for await update in p.updates {
            #expect(update.page == 0 && update.language == .chinese)
            seen.merge(update.translations) { _, new in new }
            if !seen.isEmpty { break }
        }
        // "[2]" has started and "[3]" is held back: paragraph 1 showed while the stream was still open.
        #expect(seen == ["p0-0": "T:One."])
        #expect(await p.cached(page: 0) == seen)
        provider.release()
        let result = try await work.value
        #expect(result.count == 3)
        #expect(provider.requests.count == 1) // one request, one at a time, as before
    }

    @Test func switchingBackToALanguageUsesItsCache() async throws {
        let provider = FakeProvider()
        let p = pager(provider, local: true)
        let paras = [para(0, "Hello there.")]
        let japanese = TranslationLanguage.common[2]
        _ = try await p.translate(page: 0, paragraphs: paras)
        await p.setTarget(japanese)
        #expect(await p.cached(page: 0) == nil)
        _ = try await p.translate(page: 0, paragraphs: paras)
        #expect(provider.requests.count == 2)
        #expect(provider.fullRequests[1].system.contains("Japanese"))
        await p.setTarget(.chinese)
        let back = try await p.translate(page: 0, paragraphs: paras)
        #expect(back == ["p0-0": "T:Hello there."])
        #expect(provider.requests.count == 2) // no new model call
        #expect(await p.cached(page: 0, language: japanese) != nil)
    }

    @Test func switchingLanguageStopsTheRunningLocalRequest() async throws {
        let provider = FakeProvider(delay: .milliseconds(300))
        let p = pager(provider, local: true)
        let work = Task { try await p.translate(page: 0, paragraphs: [para(0, "Hello.")]) }
        for _ in 0..<200 where await p.inflightPages().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
        await p.setTarget(TranslationLanguage.common[2])
        await #expect(throws: CancellationError.self) { try await work.value }
        let japanese = try await p.translate(page: 0, paragraphs: [para(0, "Hello.")])
        #expect(japanese == ["p0-0": "T:Hello."])
    }
}

// MARK: Backlog sweep 2026-12-11

/// Answers one "[n] T:<text>" per paragraph, but takes `stopDelay` to stop even when cancelled (like a server that
/// keeps generating for a moment after the connection drops). Counts how many requests run at once.
private final class SlowToStopProvider: ModelProvider, Sendable {
    private final class Step: Sendable { let done = Mutex(false) }
    private let running = Mutex<(now: Int, max: Int)>((0, 0))
    private let log = Mutex<[String]>([])
    let stopDelay: Duration

    init(stopDelay: Duration = .milliseconds(150)) { self.stopDelay = stopDelay }

    var maxConcurrent: Int { running.withLock { $0.max } }
    var requests: [String] { log.withLock { $0 } }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let user = request.turns.last?.text ?? ""
        log.withLock { $0.append(user) }
        let step = Step(), delay = stopDelay
        return AsyncThrowingStream(unfolding: {
            if step.done.withLock({ $0 }) { return nil }
            step.done.withLock { $0 = true }
            self.running.withLock { $0.now += 1; $0.max = max($0.max, $0.now) }
            await Task { try? await Task.sleep(for: delay) }.value // not cancellable from here
            self.running.withLock { $0.now -= 1 }
            guard let close = user.firstIndex(of: "]") else { return nil }
            return .text(String(user[...close]) + " T:" + user[user.index(after: close)...].trimmingCharacters(in: .whitespaces))
        })
    }

    func listModels() async throws -> [String] { [] }
}

@Suite(.timeLimit(.minutes(1))) struct BacklogSweepTests {
    @Test func citationAtALineStartIsNotTheNextParagraph() {
        let paras = [para(0, "a"), para(1, "b"), para(2, "c")]
        // "[3]" and "[1]" inside paragraph 1/2 are citations: only the expected next number opens a paragraph.
        let out = TranslationFormat.parse("[1] 甲\n[3] 引用文献\n[2] 乙\n[1] Smith 2020\n[3] 丙", for: paras)
        #expect(out == ["p0-0": "甲 [3] 引用文献", "p0-1": "乙 [1] Smith 2020", "p0-2": "丙"])
        // A skipped paragraph still works: a later number after a blank line (or at the start) opens it.
        #expect(TranslationFormat.parse("[1] 甲\n\n[3] 丙", for: paras) == ["p0-0": "甲", "p0-2": "丙"])
        #expect(TranslationFormat.parse("[2] 乙\n\n[3] 丙", for: paras) == ["p0-1": "乙", "p0-2": "丙"])
        // Live paragraphs: a citation line doesn't finish paragraph 1 early.
        #expect(TranslationFormat.completed("[1] 甲\n[3] 引用", for: paras).isEmpty)
        #expect(TranslationFormat.completed("[1] 甲\n[3] 引用\n[2] 乙", for: paras) == ["p0-0": "甲 [3] 引用"])
    }

    @Test func cancelAllKeepsTheTurnUntilTheRunningRequestHasStopped() async throws {
        let provider = SlowToStopProvider()
        let p = TranslationPager(config: TranslationPagerConfig(provider: provider, target: .chinese, budget: 12_000, isLocal: true))
        let first = Task { try await p.translate(page: 0, paragraphs: [para(0, "First.", page: 0)]) }
        await waitUntil("the first request") { provider.requests.count == 1 }
        await p.cancelAll()
        let second = try await p.translate(page: 1, paragraphs: [para(0, "Second.", page: 1)])
        #expect(second == ["p1-0": "T:Second."])
        #expect(provider.maxConcurrent == 1) // the new request waited for the cancelled one to stop
        _ = try? await first.value
    }

    @Test func promotedLookAheadPageKeepsAllItsChunksUrgent() async throws {
        let provider = FakeProvider(delay: .milliseconds(80))
        let p = pager(provider, local: true)
        let big = (0..<2).map { para($0, String(repeating: "word ", count: 200), page: 5) } // 1,000 chars: 2 chunks
        let visible = Task { try await p.translate(page: 0, paragraphs: [para(0, "Zero.", page: 0)]) }
        await waitUntil("page 0 running") { await p.inflightPages().contains(0) }
        await p.prefetch([5: big])
        await waitUntil("page 5 waiting") { await p.waitingPages().contains { $0.page == 5 } }
        let scrolled = Task { try await p.translate(page: 5, paragraphs: big) } // the user scrolls to page 5
        await waitUntil("page 5 promoted") { await p.waitingPages().contains { $0.page == 5 && $0.urgent } }
        let other = Task { try await p.translate(page: 8, paragraphs: [para(0, "Eight.", page: 8)]) }
        // Chunk 1 of page 5 runs, page 8 takes the next turn, chunk 2 of page 5 then waits: still as visible work.
        await waitUntil("page 8 started") { provider.requests.contains("[1] Eight.") }
        await waitUntil("chunk 2 waiting") { await p.waitingPages().contains { $0.page == 5 } }
        #expect(await p.waitingPages().filter { $0.page == 5 }.allSatisfy(\.urgent))
        await p.prefetch([9: [para(0, "Nine.", page: 9)]]) // look-ahead moves on: chunk 2 must not be dropped
        #expect(await p.waitingPages().contains { $0.page == 5 })
        let result = try await scrolled.value
        #expect(result.count == 2)
        _ = try await (visible.value, other.value)
        #expect(provider.requests.filter { $0.contains("word") }.count == 2) // each chunk asked once
        #expect(provider.maxConcurrent == 1)
    }

    @Test func localRequestsReportActivityAroundEachRequest() async throws {
        final class Events: Sendable { let list = Mutex<[Bool]>([]) }
        let events = Events()
        let provider = FakeProvider(delay: .milliseconds(20))
        let p = TranslationPager(config: TranslationPagerConfig(
            provider: provider, target: .chinese, budget: 12_000, isLocal: true,
            activity: { busy in events.list.withLock { $0.append(busy) } }))
        _ = try await p.translate(page: 0, paragraphs: [para(0, "One.")])
        _ = try await p.translate(page: 1, paragraphs: [para(0, "Two.", page: 1)])
        #expect(events.list.withLock { $0 } == [true, false, true, false])
    }
}
