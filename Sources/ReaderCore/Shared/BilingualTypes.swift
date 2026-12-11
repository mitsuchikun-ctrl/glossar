import CoreGraphics
import Foundation

// SHARED, FROZEN (Stage 3 Step 0). Contract: specs/stage3-interfaces.md §4. Change only via the Code Lead.

/// One block of a page in bilingual reading mode.
public struct PageParagraph: Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: Sendable, Equatable, Hashable {
        /// Running text: shown with its translation.
        case text
        /// A heading: translated, shown in heading style.
        case heading
        /// A table, chart, image or formula: shown as an image of `bounds`, never translated.
        case figure
    }

    /// Stable within one document: "p<page>-<n>" (0-based page, n-th block on the page).
    public var id: String
    /// 0-based.
    public var pageIndex: Int
    public var kind: Kind
    /// The original text ("" for figures).
    public var text: String
    /// Area on the page in PDF page space (points, origin bottom-left), for figures and "jump to this spot".
    public var bounds: CGRect
    /// UTF-16 range in `PDFPage.string` (nil for figures). `page.selection(for:)` gives the passage.
    public var range: NSRange?

    public init(id: String, pageIndex: Int, kind: Kind, text: String, bounds: CGRect, range: NSRange?) {
        self.id = id
        self.pageIndex = pageIndex
        self.kind = kind
        self.text = text
        self.bounds = bounds
        self.range = range
    }
}

/// Translation state of one page.
public enum PageTranslation: Sendable, Equatable {
    case notStarted
    case translating
    /// Paragraph id → translation (figures are absent).
    case done([String: String])
    case failed(ReaderError)
}

/// What a pager needs to translate. Built by the UI from `SettingsStore.makeProvider()` and document prep.
public struct TranslationPagerConfig: Sendable {
    public var provider: any ModelProvider
    /// Translation goes into this language (`AppLanguage.translationTarget(for:)` of the page text).
    public var target: TranslationLanguage
    /// Key terms from document prep (`PreparedDocument.overview`), so terms are translated the same way everywhere.
    public var glossary: String?
    /// Characters per request (the provider budget).
    public var budget: Int
    public var isLocal: Bool
    public var thinks: Bool
    /// Pages after the visible one translated ahead of time (default: 1 for local models, 2 online).
    public var lookAhead: Int
    /// Local models: told `true` when a translation request goes out and `false` once it is over, so background
    /// document prep can step aside while the model is busy translating.
    public var activity: (@Sendable (Bool) async -> Void)?

    public init(provider: any ModelProvider, target: TranslationLanguage, glossary: String? = nil, budget: Int,
                isLocal: Bool, thinks: Bool = false, lookAhead: Int? = nil,
                activity: (@Sendable (Bool) async -> Void)? = nil) {
        self.activity = activity
        self.provider = provider
        self.target = target
        self.glossary = glossary
        self.budget = budget
        self.isLocal = isLocal
        self.thinks = thinks
        self.lookAhead = lookAhead ?? (isLocal ? 1 : 2)
    }
}

/// Page-by-page, on-demand translation with a session cache (IDEAS §4a "Bilingual reading mode").
/// The implementation is `TranslationPager` (ReaderCore/Bilingual, Worker L).
public protocol TranslationPaging: Actor {
    /// Translates one page (or returns the cached result). Cancelling the calling task cancels the request (C10);
    /// for a local model only work not yet started is dropped, a running request finishes into the cache.
    func translate(page: Int, paragraphs: [PageParagraph]) async throws -> [String: String]
    /// The cached translation of a page, if any.
    func cached(page: Int) -> [String: String]?
    /// Queues pages to translate ahead (lower priority than `translate`). Already cached pages are skipped.
    func prefetch(_ pages: [Int: [PageParagraph]])
    /// Stops all running and queued work (closing the document, leaving the mode, changing the model).
    func cancelAll()
}

// Stage 4, Worker 3: the recent-languages list behind the bilingual language button (pure, tested).

/// Recently used translation languages, most recent first.
public enum TranslationRecents {
    public static let limit = 3

    /// `language` moved to the front; no duplicates; at most `limit`.
    public static func adding(_ language: TranslationLanguage, to recent: [TranslationLanguage]) -> [TranslationLanguage] {
        guard !language.code.isEmpty else { return recent }
        return Array(([language] + recent.filter { $0.code != language.code }).prefix(limit))
    }

    /// ⌘⇧L: the other of the two most recent languages (nil with fewer than two).
    public static func flip(from current: TranslationLanguage, recent: [TranslationLanguage]) -> TranslationLanguage? {
        guard recent.count >= 2 else { return nil }
        return recent[0].code == current.code ? recent[1] : recent[0]
    }

    /// The language menu: recent first, then the common ones not already listed.
    public static func menu(recent: [TranslationLanguage]) -> (recent: [TranslationLanguage], common: [TranslationLanguage]) {
        let codes = Set(recent.map(\.code))
        return (recent, TranslationLanguage.common.filter { !codes.contains($0.code) })
    }
}
