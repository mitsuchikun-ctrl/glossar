import Foundation

// SHARED, FROZEN (Stage 6 Step 0). Notes: Worker 1. Read by Worker 2 (Share export).

/// One saved piece (IDEAS §6): the quote, the question, the answer (or the part the user selected), where it came from.
public struct SavedNote: Sendable, Equatable, Codable, Identifiable {
    public var id: UUID
    public var documentName: String
    /// Absolute path of the document (for the link back); nil for web pages opened from a cache file.
    public var documentPath: String?
    /// 0-based; nil when the answer isn't tied to a page.
    public var pageIndex: Int?
    public var quote: String?
    public var question: String?
    public var answer: String
    public var savedAt: Date

    public init(id: UUID = UUID(), documentName: String, documentPath: String?, pageIndex: Int?, quote: String?,
                question: String?, answer: String, savedAt: Date = Date()) {
        self.id = id
        self.documentName = documentName
        self.documentPath = documentPath
        self.pageIndex = pageIndex
        self.quote = quote
        self.question = question
        self.answer = answer
        self.savedAt = savedAt
    }
}

/// One word or phrase saved to `Vocabulary.md` (IDEAS §6 Bonus).
public struct VocabularyEntry: Sendable, Equatable, Codable, Identifiable {
    public var id: UUID
    public var term: String
    public var meaning: String
    public var sentence: String?
    public var documentName: String?
    public var savedAt: Date

    public init(id: UUID = UUID(), term: String, meaning: String, sentence: String?, documentName: String?,
                savedAt: Date = Date()) {
        self.id = id
        self.term = term
        self.meaning = meaning
        self.sentence = sentence
        self.documentName = documentName
        self.savedAt = savedAt
    }
}

/// Markdown for notes (Worker 1 implements; Worker 2 shares it).
public enum NotesMarkdown {
    /// The whole note file for one document: a title, then each saved piece (page heading, > quote, **Q:**, **A:**,
    /// link back `glossar://open?file=…&page=…`).
    public static func document(_ notes: [SavedNote], title: String) -> String {
        var out = "# \(oneLine(title))\n"
        for item in notes { out += "\n" + Self.note(item) }
        return out
    }

    /// One saved piece, same format.
    public static func note(_ note: SavedNote) -> String {
        var lines: [String] = []
        let label = headingLabel(note)
        if let page = note.pageIndex {
            lines.append(label.isEmpty ? "## p.\(page + 1)" : "## p.\(page + 1) \u{00B7} \(label)")
        } else {
            lines.append("## \(label.isEmpty ? "Note" : label)")
        }
        if let quote = note.quote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty {
            lines.append(blockquote(quote))
        }
        if let question = note.question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty {
            lines.append("**Q:** \(oneLine(question))")
        }
        lines.append("**A:** \(note.answer.trimmingCharacters(in: .whitespacesAndNewlines))")
        if let link = openLink(path: note.documentPath, pageIndex: note.pageIndex) {
            let text = note.pageIndex.map { "Open at page \($0 + 1)" } ?? "Open document"
            lines.append("")
            lines.append("[\(text)](\(link))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `Vocabulary.md`.
    public static func vocabulary(_ entries: [VocabularyEntry]) -> String {
        var out = "# Vocabulary\n"
        for entry in entries {
            out += "\n## \(oneLine(entry.term))\n"
            out += entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            if let sentence = entry.sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                out += "\n" + blockquote(sentence) + "\n"
            }
            if let name = entry.documentName, !name.isEmpty {
                out += "\n*\(oneLine(name))*\n"
            }
        }
        return out
    }

    /// `glossar://open?file=<percent-encoded absolute path>&page=<1-based>`; nil without a path.
    public static func openLink(path: String?, pageIndex: Int?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        var link = "glossar://open?file=" + percentEncode(path)
        if let pageIndex { link += "&page=\(pageIndex + 1)" }
        return link
    }

    /// Path and 0-based page from a `glossar://open?…` link.
    public static func parseOpenLink(_ url: URL) -> (path: String, pageIndex: Int?)? {
        guard url.scheme == "glossar", url.host == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "file" })?.value, !path.isEmpty else { return nil }
        let page = items.first(where: { $0.name == "page" })?.value.flatMap(Int.init).map { max(0, $0 - 1) }
        return (path, page)
    }

    /// Unreserved characters and `/` stay; everything else (spaces, `&`, `#`, `(`, `)`, Chinese…) is %-encoded.
    static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~/")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// The heading after the page: the start of the quote (or the question, or the answer).
    static func headingLabel(_ note: SavedNote) -> String {
        let source = [note.quote, note.question, note.answer]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        return shorten(oneLine(source), to: 48)
    }

    static func shorten(_ s: String, to limit: Int) -> String {
        guard s.count > limit else { return s }
        let cut = String(s.prefix(limit))
        // Latin text: end on a word boundary when one is close.
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit * 2 / 3 {
            return String(cut[..<space]) + "\u{2026}"
        }
        return cut + "\u{2026}"
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func blockquote(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? ">" : "> " + t
            }
            .joined(separator: "\n")
    }
}
