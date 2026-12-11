import Foundation

/// A small block-level Markdown parser for answers. Inline styling (bold, code, links) is left to
/// `AttributedString(markdown:)` in the view.
public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(ordered: Bool, items: [String])
    case code(String)
    case quote(String)
    case table(rows: [[String]])
    /// A picture the app draws from a fenced block: ```chart / ```mermaid / ```svg (Stage 2b, "Pictures in answers").
    case visual(kind: VisualKind, source: String)
}

/// SHARED (Stage 2b). The kinds of pictures AI Reader draws from model-written text.
public enum VisualKind: String, Sendable, Equatable, CaseIterable {
    case chart, mermaid, svg
}

public enum MarkdownBlocks {
    /// For streaming: the text to render while tokens still arrive. Prose streams as is, but a last line that
    /// is still being written and could change meaning (list item, table row, heading, quote, code fence)
    /// is held back until its newline arrives, so lists and tables don't jump.
    public static func streamingPrefix(_ text: String) -> String {
        guard let nl = text.lastIndex(of: "\n") else {
            return looksStructured(text) ? "" : text
        }
        let tail = text[text.index(after: nl)...]
        return looksStructured(String(tail)) ? String(text[...nl]) : text
    }

    static func looksStructured(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return false }
        if t.hasPrefix("|") || t.hasPrefix("#") || t.hasPrefix(">") || t.hasPrefix("```") { return true }
        if t.hasPrefix("-") || t.hasPrefix("*") || t.hasPrefix("+") { return t.count < 3 || t.dropFirst().first == " " }
        if let first = t.first, first.isNumber {
            let digits = t.prefix(while: { $0.isNumber })
            let rest = t.dropFirst(digits.count)
            return rest.isEmpty || rest.hasPrefix(".") || rest.hasPrefix(")")
        }
        return false
    }

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var listItems: [String] = []
        var listOrdered = false
        var quoteLines: [String] = []
        var tableRows: [[String]] = []
        var codeLines: [String]?
        var codeKind: VisualKind?

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        func flushList() {
            if !listItems.isEmpty { blocks.append(.list(ordered: listOrdered, items: listItems)); listItems = [] }
        }
        func flushQuote() {
            if !quoteLines.isEmpty { blocks.append(.quote(quoteLines.joined(separator: "\n"))); quoteLines = [] }
        }
        func flushTable() {
            if !tableRows.isEmpty { blocks.append(.table(rows: tableRows)); tableRows = [] }
        }
        /// A finished chart/mermaid/svg fence is a picture. While it is still streaming it is an empty picture
        /// (the view shows a quiet "Drawing…"), never half of one. Other fences stay code.
        func appendFence(_ lines: [String], kind: VisualKind?, finished: Bool) {
            guard let kind else { blocks.append(.code(lines.joined(separator: "\n"))); return }
            let source = lines.joined(separator: "\n")
            if !finished { blocks.append(.visual(kind: kind, source: "")) }
            else if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.visual(kind: kind, source: source)) }
        }
        func flushAll() { flushParagraph(); flushList(); flushQuote(); flushTable() }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .init(charactersIn: "\r"))
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if codeLines != nil {
                if trimmed.hasPrefix("```") {
                    appendFence(codeLines!, kind: codeKind, finished: true)
                    codeLines = nil
                } else {
                    codeLines!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flushAll(); codeLines = []
                codeKind = VisualKind(rawValue: String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased())
                continue
            }
            if trimmed.isEmpty { flushAll(); continue }

            if let h = headingMatch(trimmed) {
                flushAll(); blocks.append(.heading(level: h.level, text: h.text)); continue
            }
            if let item = bulletItem(trimmed) {
                flushParagraph(); flushQuote(); flushTable()
                if !listItems.isEmpty, listOrdered != item.ordered { flushList() }
                listOrdered = item.ordered
                listItems.append(item.text)
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph(); flushList(); flushTable()
                quoteLines.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if trimmed.hasPrefix("|") {
                flushParagraph(); flushList(); flushQuote()
                let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                    .dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
                let isRule = !cells.isEmpty && cells.allSatisfy { $0.allSatisfy { "-: ".contains($0) } && $0.contains("-") }
                if !isRule { tableRows.append(Array(cells)) }
                continue
            }
            // Continuation of a list item (indented text) or a paragraph line.
            if !listItems.isEmpty, line.hasPrefix(" ") {
                listItems[listItems.count - 1] += " " + trimmed
                continue
            }
            flushList(); flushQuote(); flushTable()
            paragraph.append(trimmed)
        }
        if let codeLines { appendFence(codeLines, kind: codeKind, finished: false) } // unterminated while streaming
        flushAll()
        return blocks
    }

    static func headingMatch(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        for c in line { if c == "#" { level += 1 } else { break } }
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return (level, line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    static func bulletItem(_ line: String) -> (ordered: Bool, text: String)? {
        for marker in ["- ", "* ", "• ", "+ "] where line.hasPrefix(marker) {
            return (false, String(line.dropFirst(marker.count)))
        }
        var digits = 0
        for c in line { if c.isNumber, c.isASCII { digits += 1 } else { break } }
        if digits > 0, digits < 4 {
            let rest = line.dropFirst(digits)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return (true, String(rest.dropFirst(2))) }
        }
        return nil
    }
}
