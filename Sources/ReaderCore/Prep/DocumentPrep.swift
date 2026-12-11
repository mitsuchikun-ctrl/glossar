import CryptoKit
import Foundation

/// How the one-time overview request is made. Nil provider or the demo provider means "skip the step".
public struct OverviewConfig: Sendable {
    public var provider: any ModelProvider
    public var language: AppLanguage
    /// Characters the model can take (the ContextBuilder budget).
    public var budget: Int
    public var isLocal: Bool
    public var thinks: Bool

    public init(provider: any ModelProvider, language: AppLanguage, budget: Int, isLocal: Bool, thinks: Bool = false) {
        self.provider = provider
        self.language = language
        self.budget = budget
        self.isLocal = isLocal
        self.thinks = thinks
    }
}

/// Finished preps kept for the app session (RAM only), so reopening a document is instant.
public actor PrepCache {
    public static let shared = PrepCache()
    static let limit = 6
    private var items: [String: PreparedDocument] = [:]
    private var order: [String] = []

    public static func key(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func get(_ key: String) -> PreparedDocument? {
        guard let item = items[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return item
    }

    public func put(_ key: String, _ doc: PreparedDocument) {
        items[key] = doc
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.limit { items[order.removeFirst()] = nil }
    }
}

/// Per-document prep: all page text, the page index, then (once) a model-written overview. Runs off the main thread.
/// Asking never waits for it: `snapshot()` returns whatever is ready (nil before the text is extracted).
public actor DocumentPrep {
    private var prepared: PreparedDocument?
    public private(set) var isFinished = false

    public init() {}

    public func snapshot() -> PreparedDocument? { prepared }

    /// Runs the steps. The overview is skipped when the whole text fits the model (it is sent whole anyway),
    /// when there is no provider, and for the demo provider. Cancellation stops quietly; running it again
    /// keeps the text already extracted and only redoes what is missing.
    public func prepare(source: DocumentTextIndex, cacheKey: String?, title: String? = nil, overview: OverviewConfig?,
                        cache: PrepCache = .shared) async {
        defer { isFinished = true }
        if prepared != nil {
            // Text already extracted by an earlier run.
        } else if let cacheKey, let hit = await cache.get(cacheKey) {
            prepared = hit
        } else {
            let pages = await source.allPageTexts()
            guard !Task.isCancelled else { return }
            prepared = PreparedDocument(pages: pages)
        }
        guard var doc = prepared else { return }
        if doc.overview == nil, let overview,
           !doc.fitsWhole(title: title, budget: overview.budget),
           doc.characterCount > 0 {
            let headings = await source.headings()
            if let text = await Self.makeOverview(doc: doc, title: title, headings: headings, config: overview) {
                doc.overview = text
                prepared = doc
            }
        }
        guard !Task.isCancelled else { return }
        if let cacheKey { await cache.put(cacheKey, doc) }
    }

    /// Longest overview kept, in characters (about 250 words).
    static let overviewCap = 1_800
    /// Local models: page openings sent, and answer room (thinking off; 250 words fit).
    static let localSampleCap = 6_000
    static let localOverviewMaxTokens = 480

    /// Asks the model once. Returns nil for the demo provider, on any error, or on an empty answer.
    public static func makeOverview(doc: PreparedDocument, title: String?, headings: [String],
                                    config: OverviewConfig) async -> String? {
        if config.provider is DemoProvider { return nil }
        let request = overviewRequest(doc: doc, title: title, headings: headings, config: config)
        var text = ""
        do {
            for try await event in config.provider.stream(request) {
                if case .text(let chunk) = event { text += chunk }
            }
        } catch {
            return nil
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return clean.count > overviewCap ? String(clean.prefix(overviewCap)) + "…" : clean
    }

    /// Local models get a lean request: less text in, no thinking, a short answer, the usual deadline.
    static func overviewRequest(doc: PreparedDocument, title: String?, headings: [String], config: OverviewConfig) -> ModelRequest {
        let cap = min(config.isLocal ? localSampleCap : 12_000, config.budget * 6 / 10)
        let samples = pageOpenings(doc.pages, cap: cap)
        var request = ModelRequest(
            system: Prompts.overviewSystem(language: config.language),
            turns: [ChatTurn(role: .user, text: Prompts.overviewUser(title: title, headings: headings, samples: samples))],
            maxTokens: ModelRequest.tokenLimit(isLocal: config.isLocal, thinks: config.thinks),
            kind: .ask, question: "", quote: nil)
        if config.isLocal {
            request.thinking = .off
            request.maxTokens = localOverviewMaxTokens
            request.answerDeadline = ModelRequest.localAnswerDeadline
        }
        return request
    }

    /// "p.N: first characters" for every page, each sharing `cap` evenly (at least 60 characters).
    static func pageOpenings(_ pages: [String], cap: Int) -> String {
        guard !pages.isEmpty else { return "" }
        let each = max(60, cap / pages.count)
        var out: [String] = []
        var used = 0
        for (i, p) in pages.enumerated() {
            let flat = p.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !flat.isEmpty else { continue }
            let line = "p.\(i + 1): " + String(flat.prefix(each))
            if used + line.count > max(cap, 600) { break }
            out.append(line)
            used += line.count + 1
        }
        return out.joined(separator: "\n")
    }
}

/// A tiny request that gets a local model loaded before the first question. Never reports errors.
public enum ModelWarmup {
    public static func shouldWarm(_ kind: ProviderKind) -> Bool { kind.isLocal }

    public static func run(_ provider: any ModelProvider) async {
        if provider is DemoProvider { return }
        let request = ModelRequest(system: "Reply with OK.", turns: [ChatTurn(role: .user, text: "Hi")],
                                   maxTokens: 1, kind: .ask, question: "", quote: nil)
        do {
            for try await _ in provider.stream(request) { if Task.isCancelled { return } }
        } catch {
            // Quiet by design: warm-up is only a head start.
        }
    }
}
