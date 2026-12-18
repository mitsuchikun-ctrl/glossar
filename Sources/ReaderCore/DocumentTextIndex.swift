import Foundation
import PDFKit

public struct OutlineEntry: Sendable, Equatable {
    public var title: String
    public var pageIndex: Int
    public var level: Int
}

public struct SearchHit: Sendable, Equatable {
    public var pageIndex: Int
    public var location: Int
    public var length: Int
}

/// Text extraction off the main thread, on its own PDFDocument copy (PDFKit isn't thread-safe, C7).
public actor DocumentTextIndex {
    private enum Source { case data(Data), url(URL) }
    private let source: Source
    private var opened = false
    private var openedDocument: PDFDocument?
    /// Parsed on first use, on the actor's executor: opening a file never builds this copy on the main thread (C7).
    private var document: PDFDocument? {
        if !opened {
            opened = true
            switch source {
            case .data(let data): openedDocument = PDFDocument(data: data)
            case .url(let url): openedDocument = PDFDocument(url: url)
            }
        }
        return openedDocument
    }
    /// Most pages kept in memory (a full-document search or quote scan must not hold the whole text).
    static let pageCacheLimit = 64
    private var pageCache: [Int: String] = [:]
    /// Page indexes, least recently used first.
    private var pageOrder: [Int] = []
    private var outlineCache: [OutlineEntry]?
    /// Words read from scanned pages (v0.4): used in place of the page's own (empty) text. Set by `setRecognizedText`.
    private var recognized: [Int: String] = [:]

    public init(data: Data) {
        source = .data(data)
    }

    public init(url: URL) {
        source = .url(url)
    }

    public var pageCount: Int { document?.pageCount ?? 0 }
    public var isLocked: Bool { document?.isLocked ?? false }

    public func unlock(_ password: String) -> Bool {
        guard let document, document.unlock(withPassword: password) else { return false }
        pageCache = [:]
        pageOrder = []
        outlineCache = nil
        return true
    }

    public var title: String? {
        guard let document else { return nil }
        let raw = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty == false) ? t : nil
    }

    /// A scanned page was read: this is its text from now on (search, quotes and the AI's context all use it). Pass the
    /// text exactly as PDFKit reports it for the page that is shown, so character positions match.
    public func setRecognizedText(_ text: String, forPage index: Int) {
        recognized[index] = text
        pageCache[index] = nil
        if let i = pageOrder.lastIndex(of: index) { pageOrder.remove(at: i) }
    }

    /// Which pages have no text of their own (the scan reader's input), read from this copy of the document.
    public func pagesWithText() -> [Bool] {
        guard let document, !document.isLocked else { return [] }
        return (0..<document.pageCount).map { i in
            !(document.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func pageText(_ index: Int) -> String? {
        if let cached = pageCache[index] {
            if let i = pageOrder.lastIndex(of: index) { pageOrder.remove(at: i) }
            pageOrder.append(index)
            return cached
        }
        guard let document, index >= 0, index < document.pageCount, let page = document.page(at: index) else { return nil }
        let text = recognized[index] ?? page.string ?? ""
        pageCache[index] = text
        pageOrder.append(index)
        if pageOrder.count > Self.pageCacheLimit {
            pageCache[pageOrder.removeFirst()] = nil
        }
        return text
    }

    /// Every page's text, read straight from the document (not through the small LRU cache, so a long file does
    /// not evict what a question needs). Yields between pages so searches and questions are never stuck behind it.
    public func allPageTexts() async -> [String] {
        guard let document, !document.isLocked else { return [] }
        var out: [String] = []
        out.reserveCapacity(document.pageCount)
        for i in 0..<document.pageCount {
            if Task.isCancelled { return out }
            out.append(recognized[i] ?? document.page(at: i)?.string ?? "")
            if i % 8 == 7 { await Task.yield() }
        }
        return out
    }

    /// True when any of the first pages carries selectable text (scanned PDFs have none).
    public func hasTextLayer(sampling pages: Int = 12) -> Bool {
        guard let document, !document.isLocked else { return true }
        for i in 0..<min(pages, document.pageCount) {
            if let t = pageText(i), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        return false
    }

    public func outline() -> [OutlineEntry] {
        if let outlineCache { return outlineCache }
        var entries: [OutlineEntry] = []
        func walk(_ node: PDFOutline, level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                   let page = child.destination?.page, let document {
                    entries.append(OutlineEntry(title: label, pageIndex: document.index(for: page), level: level))
                }
                walk(child, level: level + 1)
            }
        }
        if let root = document?.outlineRoot { walk(root, level: 0) }
        outlineCache = entries
        return entries
    }

    public func headings() -> [String] {
        outline().map { String(repeating: "  ", count: $0.level) + $0.title }
    }

    /// Last outline entry at or before the page.
    public func nearestHeading(pageIndex: Int) -> String? {
        outline().last(where: { $0.pageIndex <= pageIndex })?.title
    }

    /// First page containing the text, for `--demo-quote`.
    public func pageContaining(_ text: String) -> Int? {
        guard let document else { return nil }
        for i in 0..<document.pageCount {
            if let t = pageText(i), t.contains(text) || TextMatcher.range(of: text, in: t) != nil { return i }
        }
        return nil
    }

    public func search(_ query: String, limit: Int = 500) -> [SearchHit] {
        guard let document, !query.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for i in 0..<document.pageCount {
            guard let text = pageText(i) as NSString? else { continue }
            var range = NSRange(location: 0, length: text.length)
            while range.length > 0 {
                let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: range)
                if r.location == NSNotFound { break }
                hits.append(SearchHit(pageIndex: i, location: r.location, length: r.length))
                if hits.count >= limit { return hits }
                range = NSRange(location: r.location + r.length, length: text.length - r.location - r.length)
            }
        }
        return hits
    }

    /// Everything the ContextBuilder needs from the document for one quote.
    public func contextPieces(pageIndex: Int, quote: String) -> (title: String?, headings: [String], nearest: String?,
                                                               before: String, after: String) {
        let parts = ContextBuilder.surroundingParts(pageText: { self.pageTextSync($0) }, pageIndex: pageIndex, quote: quote)
        return (title, headings(), nearestHeading(pageIndex: pageIndex), parts.before, parts.after)
    }

    private func pageTextSync(_ i: Int) -> String? { pageText(i) }
}
