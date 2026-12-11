import Foundation

// OWNER: Stage 6 Worker 2 (Share export). Pure Markdown assembly for Apple's Share button (IDEAS §6).

/// `glossar://open?file=<absolute path>&page=<1-based>`: reopens the file at that page (handled by `NoteLinkHandler`).
public enum GlossarLink {
    public static func open(path: String, page: Int?) -> URL? {
        // The notes' own format (Worker 1), so shared answers and saved notes open the same way.
        NotesMarkdown.openLink(path: path, pageIndex: page.map { $0 - 1 }).flatMap(URL.init(string:))
    }
}

/// One finished answer, ready to share: the question, the passage it was about, and the answer's Markdown
/// (visual blocks still as ```chart / ```mermaid / ```svg fences; quotes already linked by `ShareMarkdown.answerBody`).
public struct SharedAnswer: Sendable, Equatable {
    public var question: String?
    public var quote: String?
    /// 1-based page of the quote, when it came from a page of this document.
    public var quotePage: Int?
    public var body: String

    public init(question: String?, quote: String?, quotePage: Int?, body: String) {
        self.question = question
        self.quote = quote
        self.quotePage = quotePage
        self.body = body
    }
}

/// A passage the AI quoted from this document (verified), for the "Highlights" part of File → Share.
public struct SharedQuote: Sendable, Equatable, Hashable {
    public var text: String
    /// 1-based.
    public var page: Int
    public init(text: String, page: Int) {
        self.text = text
        self.page = page
    }
}

public enum ShareMarkdown {
    // MARK: Answers

    /// The answer as Markdown for other apps: quotes from this document link back to the page with `glossar://`
    /// (the in-app quote links mean nothing outside Glossar); quotes from other documents stay plain text with
    /// their page tag. `documentPath` nil (no file on disk): plain text too.
    public static func answerBody(_ parsed: ParsedAnswer, documentPath: String?) -> String {
        var out = ""
        for segment in parsed.segments {
            switch segment {
            case .text(let t):
                out += t
            case .quote(let q, let match):
                let text = "\u{201C}\(escape(q.text))\u{201D}"
                let page = match.map { $0.pageIndex + 1 } ?? q.page
                let doc = q.document.map { "\($0) " } ?? ""
                if match != nil, q.document == nil, let path = documentPath, let url = GlossarLink.open(path: path, page: page) {
                    out += "[\(text) (p.\(page))](\(url.absoluteString))"
                } else {
                    out += page > 0 ? "\(text) (\(doc)p.\(page))" : text
                }
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One answer: `heading` (the question) at `level`, the quote as a blockquote with its page link, the answer.
    public static func answer(_ a: SharedAnswer, level: Int, documentPath: String?) -> String {
        var parts: [String] = []
        if let q = a.question?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            parts.append(String(repeating: "#", count: max(1, min(level, 6))) + " " + q.replacingOccurrences(of: "\n", with: " "))
        }
        if let quote = a.quote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty {
            parts.append(blockquote(quote, page: a.quotePage, documentPath: documentPath))
        }
        parts.append(a.body.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts.joined(separator: "\n\n")
    }

    /// `> text` lines, then `> — [p.12](glossar://…)` when the page is known.
    public static func blockquote(_ text: String, page: Int?, documentPath: String?) -> String {
        var lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { "> " + $0 }
        if let page {
            if let path = documentPath, let url = GlossarLink.open(path: path, page: page) {
                lines.append("> \u{2014} [p.\(page)](\(url.absoluteString))")
            } else {
                lines.append("> \u{2014} p.\(page)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A single answer shared on its own: the document name as the title, then the answer.
    public static func single(_ a: SharedAnswer, documentName: String, documentPath: String?) -> String {
        "# " + documentName + "\n\n" + answer(a, level: 2, documentPath: documentPath) + "\n"
    }

    /// The chat of one document: every answer under a `## heading`, questions as `###`.
    public static func chat(_ answers: [SharedAnswer], heading: String, documentPath: String?) -> String {
        guard !answers.isEmpty else { return "" }
        return "## " + heading + "\n\n" + answers.map { answer($0, level: 3, documentPath: documentPath) }
            .joined(separator: "\n\n")
    }

    /// The passages quoted by the AI, in page order, duplicates removed, each as a blockquote with its page link.
    public static func quotes(_ quotes: [SharedQuote], heading: String, documentPath: String?) -> String {
        var seen = Set<SharedQuote>()
        let unique = quotes.filter { seen.insert($0).inserted }.enumerated()
            .sorted { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }.map(\.element)
        guard !unique.isEmpty else { return "" }
        return "## " + heading + "\n\n" + unique.map { blockquote($0.text, page: $0.page, documentPath: documentPath) }
            .joined(separator: "\n\n")
    }

    // MARK: Whole document (File → Share)

    /// A part that comes with its own `# Title` (e.g. `NotesMarkdown.document`): every heading moves one level
    /// down and the title becomes `## heading`. A part without a title gets `## heading` on top.
    public static func section(_ markdown: String, heading: String) -> String {
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return "" }
        var lines = demoted(body).components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("## ") {
            lines[0] = "## " + heading
            return lines.joined(separator: "\n")
        }
        return "## " + heading + "\n\n" + lines.joined(separator: "\n")
    }

    /// `# Document name`, then the non-empty parts separated by blank lines.
    public static func document(title: String, parts: [String]) -> String {
        let body = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return (["# " + title] + body).joined(separator: "\n\n") + "\n"
    }

    /// Headings one level down (`#` → `##`, at most `######`); fenced code is left alone.
    public static func demoted(_ markdown: String) -> String {
        var inFence = false
        return markdown.components(separatedBy: "\n").map { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inFence.toggle(); return line }
            guard !inFence, let h = MarkdownBlocks.headingMatch(t), h.level < 6 else { return line }
            return String(repeating: "#", count: h.level + 1) + " " + h.text
        }.joined(separator: "\n")
    }

    // MARK: Pictures

    /// The finished ```chart / ```mermaid / ```svg blocks, in the order `MarkdownBlocks.parse` finds them.
    public static func visuals(in markdown: String) -> [(kind: VisualKind, source: String)] {
        MarkdownBlocks.parse(markdown).compactMap {
            if case .visual(let kind, let source) = $0, !source.isEmpty { (kind, source) } else { nil }
        }
    }

    /// Replaces each finished picture fence with what `replacement(index, kind)` returns (index counts pictures
    /// in the same order as `visuals(in:)`); nil keeps the fence as it is. Other code fences are untouched.
    public static func replacingVisuals(in markdown: String, _ replacement: (Int, VisualKind) -> String?) -> String {
        var out: [String] = []
        var fence: [String]?
        var kind: VisualKind?
        var index = 0
        for line in markdown.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if var open = fence {
                open.append(line)
                if t.hasPrefix("```") {
                    let source = open.dropFirst().dropLast().joined(separator: "\n")
                    if let kind, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let r = replacement(index, kind) { out.append(r) } else { out += open }
                        index += 1
                    } else {
                        out += open
                    }
                    fence = nil
                } else {
                    fence = open
                }
                continue
            }
            if t.hasPrefix("```") {
                fence = [line]
                kind = VisualKind(rawValue: String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased())
                continue
            }
            out.append(line)
        }
        if let fence { out += fence }
        return out.joined(separator: "\n")
    }

    /// `![alt](relative/path.png)` with spaces and brackets escaped so Obsidian, Typora and Logseq all read it.
    public static func imageLink(alt: String, relativePath: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))
        let path = relativePath.addingPercentEncoding(withAllowedCharacters: allowed) ?? relativePath
        return "![\(escape(alt))](\(path))"
    }

    // MARK: Files

    /// A file name from a document name: no extension, no `/` or `:`, never empty.
    public static func fileBaseName(_ documentName: String) -> String {
        let base = (documentName as NSString).deletingPathExtension
        let clean = base.map { "/:\\".contains($0) ? "-" : $0 }
        let s = String(clean).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return s.isEmpty ? "Glossar" : String(s.prefix(120))
    }

    /// The name Save as Markdown suggests: "Sample — <question>" (the document's extension dropped; a "." inside the
    /// question is kept), or just "Sample" without a question.
    public static func suggestedFileBase(documentName: String, question: String?) -> String {
        let doc = fileBaseName(documentName)
        let q = (question ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            .map { "/:\\".contains($0) ? "-" : $0 }
        let ask = String(q).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !ask.isEmpty else { return doc }
        return String((doc + " \u{2014} " + ask).prefix(120)).trimmingCharacters(in: .whitespaces)
    }

    /// Appends a new part to an existing note file (Obsidian vault): a rule between parts, one trailing newline.
    public static func appending(_ part: String, to existing: String?, title: String) -> String {
        let body = part.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "# " + title + "\n\n" + body + "\n"
        }
        return existing.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n\n" + body + "\n"
    }

    /// Keeps text from being read as Markdown.
    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "\\`*_[]~<>".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
