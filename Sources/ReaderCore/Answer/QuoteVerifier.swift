import Foundation

public enum QuoteVerifier {
    /// Most pages looked at for one quote whose page number is wrong or missing.
    static let maxPagesScanned = 200

    /// Looks each quote up in the real page text (the written page, then its neighbours, then the rest of
    /// the document; tolerant of whitespace, punctuation, line-break hyphens, ligatures and full-width forms).
    /// Found → `match` set; not found → stays nil (shown as plain text, never as a link).
    /// `current` is the asking tab's document (for quotes without a `Dn`).
    public static func verify(_ answer: ParsedAnswer, current: DocumentHandle,
                              sources: [DocumentHandle: any QuoteTextSource]) async -> ParsedAnswer {
        var result = answer
        var folded: [String: FoldedText] = [:]
        for (index, segment) in answer.segments.enumerated() {
            guard case .quote(let mark, _) = segment else { continue }
            let doc = mark.document ?? current
            guard let source = sources[doc] else { continue }
            let parts = TextMatcher.foldedParts(of: mark.text)
            guard !parts.isEmpty else { continue }
            let count = await source.pageCount
            guard count > 0 else { continue }
            let written = mark.page > 0 ? min(mark.page - 1, count - 1) : 0
            for page in pageOrder(start: written, count: count) {
                let key = "\(doc.number)/\(page)"
                let text: FoldedText
                if let cached = folded[key] {
                    text = cached
                } else {
                    guard let raw = await source.pageText(page) else { continue }
                    text = FoldedText(raw)
                    folded[key] = text
                }
                if let r = TextMatcher.locate(parts: parts, in: text) {
                    let match = QuoteMatch(document: doc, pageIndex: page, location: r.location, length: r.length)
                    result.segments[index] = .quote(mark, match: match)
                    break
                }
            }
        }
        return result
    }

    /// The written page, then its neighbours outward.
    static func pageOrder(start: Int, count: Int) -> [Int] {
        var order = [start]
        var step = 1
        while order.count < maxPagesScanned, start + step < count || start - step >= 0 {
            if start + step < count { order.append(start + step) }
            if start - step >= 0, order.count < maxPagesScanned { order.append(start - step) }
            step += 1
        }
        return order
    }
}

extension ParsedAnswer {
    /// Markdown for `MarkdownView`: verified quotes become `[“text” (p.N)](aireader-quote:<segment index>)`
    /// (N = the page where the text really is), unverified ones plain `“text” (p.N)`.
    public func markdown() -> String {
        var out = ""
        for (index, segment) in segments.enumerated() {
            switch segment {
            case .text(let t):
                out += t
            case .quote(let q, let match):
                let text = "\u{201C}\(Self.escape(q.text))\u{201D}"
                if let match {
                    let doc = q.document != nil ? "\(match.document) " : ""
                    out += "[\(text) (\(doc)p.\(match.pageIndex + 1))](\(QuoteLink.url(segment: index).absoluteString))"
                } else {
                    var label = text
                    if q.page > 0 { label += " (\(q.document.map { "\($0) " } ?? "")p.\(q.page))" }
                    out += label
                }
            }
        }
        return out
    }

    /// Keeps quote text from being read as Markdown.
    private static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "\\`*_[]~<>".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
