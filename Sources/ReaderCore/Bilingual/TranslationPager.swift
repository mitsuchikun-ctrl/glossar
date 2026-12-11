import Foundation

// OWNER: Worker L. `init(config:)` and the `TranslationPaging` conformance are frozen
// (specs/stage3-interfaces.md §4).

/// Numbered-paragraph prompt and answer parsing for one page of translation.
public enum TranslationFormat {
    public static func system(target: TranslationLanguage, glossary: String?) -> String {
        var text = """
        You are a precise translator inside a document reader. Translate each numbered paragraph into \(target.promptName). \
        Answer with every paragraph as "[n] translation", in the same order and with the same numbers, and nothing else: \
        no preface, no notes, no markup. Never merge, split or skip paragraphs. A heading stays a short heading. \
        Keep numbers, units, names and technical terms exact; do not round, convert or reinterpret.
        """
        if let glossary = glossary?.trimmingCharacters(in: .whitespacesAndNewlines), !glossary.isEmpty {
            text += "\n\nKey terms of this document (translate them the same way every time):\n" + String(glossary.prefix(1_200))
        }
        return text
    }

    public static func user(_ paragraphs: [PageParagraph]) -> String {
        paragraphs.enumerated().map { "[\($0.offset + 1)] \($0.element.text)" }.joined(separator: "\n\n")
    }

    /// "[n] text" blocks back to a paragraph id → translation. A single paragraph may come back without its number.
    public static func parse(_ answer: String, for paragraphs: [PageParagraph]) -> [String: String] {
        var entries: [Int: [Substring]] = [:]
        var current: Int?
        for line in scan(answer, count: paragraphs.count) {
            if let n = line.marker {
                current = n
                entries[n, default: []].append(line.text)
            } else if let current {
                entries[current, default: []].append(line.text)
            }
        }
        var out: [String: String] = [:]
        for (n, parts) in entries {
            let text = parts.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !text.isEmpty { out[paragraphs[n - 1].id] = text }
        }
        if out.isEmpty, paragraphs.count == 1 {
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out[paragraphs[0].id] = text }
        }
        return out
    }

    /// Live paragraphs: the entries already complete in a half-streamed answer. Paragraph n is complete once a later
    /// "[m]" line has started; the last one waits for the next marker or the end of the stream (then use `parse`).
    public static func completed(_ answer: String, for paragraphs: [PageParagraph]) -> [String: String] {
        guard let cut = scan(answer, count: paragraphs.count).last(where: { $0.marker != nil && $0.start > answer.startIndex })?.start
        else { return [:] }
        return parse(String(answer[..<cut]), for: paragraphs)
    }

    private struct Line {
        let start: String.Index
        /// The paragraph number this line starts, or nil when it continues the previous one.
        let marker: Int?
        let text: Substring
    }

    /// The answer's lines. A line starting with "[n]" opens paragraph n only when n is the next number expected, or a
    /// later one right after a blank line or at the very start (the model skipped a paragraph). Any other "[n]" at a
    /// line start is part of the translation (a citation such as "[3] Smith et al.").
    private static func scan(_ answer: String, count: Int) -> [Line] {
        var lines: [Line] = []
        var expected = 1
        var afterBlank = true
        var start = answer.startIndex
        while true {
            let end = answer[start...].firstIndex(of: "\n") ?? answer.endIndex
            let raw = answer[start..<end]
            if let (n, rest) = marker(in: raw), n >= expected, n <= count, n == expected || afterBlank {
                lines.append(Line(start: start, marker: n, text: rest))
                expected = n + 1
            } else {
                lines.append(Line(start: start, marker: nil, text: raw))
            }
            afterBlank = raw.allSatisfy(\.isWhitespace)
            guard end < answer.endIndex else { break }
            start = answer.index(after: end)
        }
        return lines
    }

    private static func marker(in line: Substring) -> (Int, Substring)? {
        let t = line.drop(while: { $0 == " " })
        guard t.first == "[", let close = t.firstIndex(of: "]"), let n = Int(t[t.index(after: t.startIndex)..<close]) else { return nil }
        return (n, t[t.index(after: close)...].drop(while: \.isWhitespace))
    }
}

/// Which pages to translate ahead of the visible ones.
public enum TranslationPlan {
    public static func lookAhead(after page: Int, pageCount: Int, count: Int) -> [Int] {
        guard count > 0, page + 1 < pageCount else { return [] }
        return Array((page + 1)...min(pageCount - 1, page + count))
    }
}

/// Paragraphs that just finished streaming in (live bilingual paragraphs), or a finished request.
public struct TranslationUpdate: Sendable, Equatable {
    public var language: TranslationLanguage
    public var page: Int
    /// Paragraph id → translation, only the new ones.
    public var translations: [String: String]
}

/// Page-by-page translation with look-ahead and a session cache (RAM only; dies with the document).
/// One pager per document. Online: visible pages (`translate`) run at once; look-ahead pages (`prefetch`) run one
/// after another in the background. Local: exactly one request at a time across the document, visible pages first
/// (top to bottom), then look-ahead; a request that started always finishes and is cached, even if its caller left.
/// Translations are cached per language: switching back to a language is instant (`setTarget`).
/// Each paragraph is cached and published on `updates` as soon as its "[n] …" block has streamed in.
public actor TranslationPager: TranslationPaging {
    public nonisolated let config: TranslationPagerConfig
    /// Paragraphs as they stream in (one consumer: the bilingual view).
    public nonisolated let updates: AsyncStream<TranslationUpdate>
    private nonisolated let updateSink: AsyncStream<TranslationUpdate>.Continuation
    /// The language translated into now (starts as `config.target`).
    public private(set) var target: TranslationLanguage
    private var glossary: String?
    /// Fixed per language at its first request so the prompt prefix stays the same (local prefix caching).
    private var systemPrompts: [String: String] = [:]
    /// Language code → page → paragraph id → translation.
    private var caches: [String: [Int: [String: String]]] = [:]
    private struct Job: Hashable {
        let language: String
        let page: Int
    }
    private var inflight: [Job: Task<[String: String], any Error>] = [:]
    private var queue: [Int: [PageParagraph]] = [:]
    private var drain: Task<Void, Never>?
    private var drainToken = UUID()
    /// Bumped by `cancelAll`: a waiter that sees it change was cancelled on purpose and must not restart.
    private var epoch = 0

    // Local models: one request at a time (a single GPU gets slower with every parallel stream).
    private struct Waiter {
        let id: UUID
        let page: Int
        var urgent: Bool
        let resume: CheckedContinuation<Void, any Error>
    }
    private var slot: UUID?
    private var waiters: [Waiter] = []
    private var activeRequest: Task<[String: String], any Error>?
    private var activeLanguage: String?
    /// Look-ahead pages a visible page now waits for: all their remaining chunks queue as visible work.
    private var urgentPages: Set<Int> = []

    public init(config: TranslationPagerConfig) {
        self.config = config
        self.target = config.target
        self.glossary = config.glossary
        (updates, updateSink) = AsyncStream.makeStream(of: TranslationUpdate.self, bufferingPolicy: .bufferingNewest(500))
    }

    deinit { updateSink.finish() }

    /// Key terms can arrive after the pager was made (the overview is the last prep step). Ignored once the first
    /// request went out: the system prompt never changes mid-session.
    public func setGlossary(_ text: String?) {
        if systemPrompts.isEmpty { glossary = text }
    }

    /// Switches the language. Its cache is kept (switching back is instant). Look-ahead work and requests still
    /// waiting are dropped; a running local request in the old language stops (the user wants the new one now),
    /// keeping the paragraphs that already streamed in.
    public func setTarget(_ language: TranslationLanguage) {
        guard language.code != target.code else { return }
        target = language
        queue = [:]
        urgentPages = []
        for waiter in waiters where !waiter.urgent { dropWaiter(waiter.id) }
        if let activeLanguage, activeLanguage != language.code { activeRequest?.cancel() }
    }

    /// The cached translation of a page in a given language.
    public func cached(page: Int, language: TranslationLanguage) -> [String: String]? { caches[language.code]?[page] }

    /// Translates the paragraphs of a page that aren't cached yet and returns everything cached for the page.
    /// A paragraph the model skipped is simply absent from the result (the UI offers a retry).
    public func translate(page: Int, paragraphs: [PageParagraph]) async throws -> [String: String] {
        try await translateInternal(page: page, paragraphs: paragraphs, urgent: true)
    }

    public func cached(page: Int) -> [String: String]? { caches[target.code]?[page] }

    /// Replaces the waiting look-ahead queue with these pages (lowest page first).
    public func prefetch(_ pages: [Int: [PageParagraph]]) {
        queue = pages.filter { !covered(caches[target.code]?[$0.key], $0.value, target) }
        // Look-ahead pages still waiting for their turn and no longer wanted are dropped.
        for waiter in waiters where !waiter.urgent && pages[waiter.page] == nil { dropWaiter(waiter.id) }
        guard !queue.isEmpty, drain == nil else { return }
        let token = UUID()
        drainToken = token
        drain = Task { await self.drainLoop(token) }
    }

    public func cancelAll() {
        epoch += 1
        drain?.cancel()
        drain = nil
        queue = [:]
        for task in inflight.values { task.cancel() }
        inflight = [:]
        urgentPages = []
        // The running local request stops; its turn is released only once it has (`askInTurn`), so the next
        // request never overlaps it on the model.
        activeRequest?.cancel()
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume.resume(throwing: CancellationError()) }
    }

    /// Pages waiting for their local turn, and whether as visible work (tests).
    func waitingPages() -> [(page: Int, urgent: Bool)] { waiters.map { ($0.page, $0.urgent) } }

    /// Pages being translated right now (tests and the UI's busy state).
    public func inflightPages() -> [Int] { inflight.keys.filter { $0.language == target.code }.map(\.page).sorted() }

    // MARK: Work

    private nonisolated func translatable(_ paragraphs: [PageParagraph], _ language: TranslationLanguage) -> [PageParagraph] {
        paragraphs.filter {
            $0.kind != .figure && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && language.needsTranslation($0.text)
        }
    }

    private nonisolated func covered(_ have: [String: String]?, _ paragraphs: [PageParagraph], _ language: TranslationLanguage) -> Bool {
        translatable(paragraphs, language).allSatisfy { have?[$0.id] != nil }
    }

    private func translateInternal(page: Int, paragraphs: [PageParagraph], urgent: Bool) async throws -> [String: String] {
        let startEpoch = epoch
        let language = target
        let job = Job(language: language.code, page: page)
        while true {
            if covered(caches[language.code]?[page], paragraphs, language) { return caches[language.code]?[page] ?? [:] }
            guard let running = inflight[job] else { break }
            if urgent { promote(page) }
            do {
                _ = try await Self.wait(running)
            } catch is CancellationError {
                // The shared task was cancelled by someone else (its starter gave up): if this caller is still
                // wanted, drop the dead task and start over instead of failing too.
                try Task.checkCancellation()
                if epoch != startEpoch || language.code != target.code { throw CancellationError() }
                if inflight[job] == running { inflight[job] = nil }
                continue
            }
        }
        let missing = translatable(paragraphs, language).filter { caches[language.code]?[page]?[$0.id] == nil }
        let task = Task { try await self.run(page: page, paragraphs: missing, urgent: urgent, language: language) }
        inflight[job] = task
        defer { if inflight[job] == task { inflight[job] = nil } }
        return try await Self.wait(task)
    }

    private static func wait(_ task: Task<[String: String], any Error>) async throws -> [String: String] {
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func run(page: Int, paragraphs: [PageParagraph], urgent: Bool, language: TranslationLanguage) async throws -> [String: String] {
        defer { urgentPages.remove(page) }
        for chunk in chunks(paragraphs) {
            try Task.checkCancellation()
            if config.provider is DemoProvider {
                store(try await fake(chunk, language: language), page: page, language: language)
            } else if config.isLocal {
                try await askInTurn(chunk, page: page, urgent: urgent, language: language)
            } else {
                try await ask(chunk, page: page, language: language)
            }
        }
        return caches[language.code]?[page] ?? [:]
    }

    /// Caches new paragraphs and tells the view (live paragraphs).
    private func store(_ part: [String: String], page: Int, language: TranslationLanguage) {
        let have = caches[language.code]?[page] ?? [:]
        let new = part.filter { have[$0.key] != $0.value }
        guard !new.isEmpty else { return }
        caches[language.code, default: [:]][page, default: [:]].merge(new) { _, new in new }
        updateSink.yield(TranslationUpdate(language: language, page: page, translations: new))
    }

    /// Local chunk size: small, so the first paragraphs of a page appear sooner.
    static let localChunkChars = 1_400

    /// Paragraphs grouped so one request stays within the provider budget.
    func chunks(_ paragraphs: [PageParagraph]) -> [[PageParagraph]] {
        let limit = config.isLocal ? Self.localChunkChars : min(max(config.budget / 3, 1_200), 3_500)
        var out: [[PageParagraph]] = []
        var current: [PageParagraph] = []
        var size = 0
        for p in paragraphs {
            if !current.isEmpty, size + p.text.count > limit {
                out.append(current)
                current = []
                size = 0
            }
            current.append(p)
            size += p.text.count
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Local: waits its turn, then runs to the end even if the caller gives up (the result is cached, never redone).
    /// Only `cancelAll` / `setTarget` stop a request that started; the turn passes on only once it has stopped.
    /// `config.activity` hears when the request goes out and when it is over (document prep steps aside meanwhile);
    /// the provider's answer deadline starts only here, never while the request waits for its turn.
    private func askInTurn(_ chunk: [PageParagraph], page: Int, urgent: Bool, language: TranslationLanguage) async throws {
        let id = try await acquire(page: page, urgent: urgent || urgentPages.contains(page))
        defer { release(id) }
        try Task.checkCancellation()
        if language.code != target.code { throw CancellationError() } // switched while waiting
        let request = Task { try await self.ask(chunk, page: page, language: language) }
        activeRequest = request
        activeLanguage = language.code
        await config.activity?(true)
        let result = await request.result
        if activeRequest == request { activeRequest = nil; activeLanguage = nil }
        await config.activity?(false)
        _ = try result.get()
    }

    /// Room for the answer only: about two tokens per source character, within 512...3,072.
    static func localMaxTokens(for chunk: [PageParagraph]) -> Int {
        let chars = chunk.reduce(0) { $0 + $1.text.count }
        return min(max(chars * 2, 512), ModelRequest.shortAnswerMaxTokens * 2)
    }

    /// One request; each paragraph is stored as soon as it is complete in the stream.
    @discardableResult
    private func ask(_ chunk: [PageParagraph], page: Int, language: TranslationLanguage) async throws -> [String: String] {
        let system = systemPrompts[language.code] ?? TranslationFormat.system(target: language, glossary: glossary)
        systemPrompts[language.code] = system
        var attempt = 0
        while true {
            var request = ModelRequest(
                system: system,
                turns: [ChatTurn(role: .user, text: TranslationFormat.user(chunk))],
                maxTokens: config.isLocal ? Self.localMaxTokens(for: chunk)
                    : ModelRequest.tokenLimit(isLocal: false, thinks: config.thinks, attempt: attempt),
                kind: .translate, question: "Translate the passage.", quote: nil)
            request.thinking = .off
            if config.isLocal { request.answerDeadline = ModelRequest.localAnswerDeadline }
            do {
                var text = ""
                for try await event in config.provider.stream(request) {
                    guard case .text(let piece) = event else { continue }
                    text += piece
                    // A new "[n]" marker can only appear with a "]": only then can a paragraph have finished.
                    if chunk.count > 1, piece.contains("]") {
                        store(TranslationFormat.completed(text, for: chunk), page: page, language: language)
                    }
                }
                try Task.checkCancellation()
                let parsed = TranslationFormat.parse(text, for: chunk)
                if parsed.isEmpty { throw ReaderError.emptyAnswer }
                store(parsed, page: page, language: language)
                return parsed
            } catch ReaderError.ranOutWhileThinking where !config.isLocal && attempt < 2 { // local: shown, with Retry
                attempt += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ReaderError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw ReaderError.other(error.localizedDescription)
            }
        }
    }

    private func drainLoop(_ token: UUID) async {
        while !Task.isCancelled, let page = queue.keys.min(), let paragraphs = queue.removeValue(forKey: page) {
            _ = try? await translateInternal(page: page, paragraphs: paragraphs, urgent: false)
        }
        if drainToken == token { drain = nil } // a newer loop (after cancelAll) keeps its own handle
    }

    // MARK: Local turn-taking

    /// Waits until no other local request runs. Throws `CancellationError` if the caller gives up while waiting.
    private func acquire(page: Int, urgent: Bool) async throws -> UUID {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, any Error>) in
                enqueue(Waiter(id: id, page: page, urgent: urgent, resume: resume))
            }
        } onCancel: {
            Task { await self.dropWaiter(id) }
        }
        return id
    }

    private func enqueue(_ waiter: Waiter) {
        if Task.isCancelled { waiter.resume.resume(throwing: CancellationError()); return }
        waiters.append(waiter)
        grantNext()
    }

    /// Visible pages first, top to bottom; then look-ahead pages in order.
    private func grantNext() {
        guard slot == nil, !waiters.isEmpty else { return }
        let next = waiters.indices.min { (waiters[$0].urgent ? 0 : 1, waiters[$0].page) < (waiters[$1].urgent ? 0 : 1, waiters[$1].page) }!
        let waiter = waiters.remove(at: next)
        slot = waiter.id
        waiter.resume.resume()
    }

    private func release(_ id: UUID) {
        guard slot == id else { return }
        slot = nil
        grantNext()
    }

    private func dropWaiter(_ id: UUID) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).resume.resume(throwing: CancellationError())
    }

    /// A visible page now wants a page the look-ahead queued: it moves up.
    private func promote(_ page: Int) {
        urgentPages.insert(page)
        for i in waiters.indices where waiters[i].page == page { waiters[i].urgent = true }
    }

    // MARK: Demo

    /// `--demo`: the pager makes up translations itself (the demo provider isn't asked).
    private func fake(_ chunk: [PageParagraph], language: TranslationLanguage) async throws -> [String: String] {
        try await Task.sleep(for: .milliseconds(200))
        var out: [String: String] = [:]
        for p in chunk { out[p.id] = Self.demoText(for: p, target: language) }
        return out
    }

    static func demoText(for paragraph: PageParagraph, target: TranslationLanguage) -> String {
        let words = max(2, Language.wordCount(paragraph.text))
        if target == .chinese {
            let pool = "示例译文：这里是这一段的演示翻译，真实阅读时由所选的模型逐段生成，术语在整份文档中保持一致，数字与单位保持不变。"
            return paragraph.kind == .heading ? "示例译文：标题" : String(String(repeating: pool, count: 1 + words / 18).prefix(max(14, words * 3 / 2)))
        }
        let pool = "Demo translation: this is where the translation of this paragraph appears; the chosen model writes it while you read, with key terms kept consistent. "
        return paragraph.kind == .heading ? "Demo translation: heading" : String(String(repeating: pool, count: 1 + words / 20).prefix(max(24, words * 6)))
    }
}
