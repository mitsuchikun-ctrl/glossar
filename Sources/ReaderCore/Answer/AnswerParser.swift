import Foundation

// OWNER: Worker B. Signatures frozen (specs/stage2-interfaces.md §4).

public enum AnswerParser {
    /// Markdown for a still-streaming answer: `parse(raw, isComplete: false).markdown()` with an unfinished
    /// structured last line held back (see `MarkdownBlocks.streamingPrefix`).
    public static func streamingMarkdown(_ raw: String) -> String {
        MarkdownBlocks.streamingPrefix(parse(raw, isComplete: false).markdown())
    }

    /// Splits the raw answer into text and quote segments and pulls out the memory block.
    /// `isComplete == false` while streaming: a half-written `[[…` marker or an open `<memory>` block
    /// is hidden, never shown raw. Quotes come back unverified (`match: nil`).
    ///
    /// Tolerates sloppy markup: `[[ p.12 : … ]]`, `[[p12: …]]`, `【p.12：…】`, `【【…】】`, `[[第12页：…]]`,
    /// `[[D2 p.3: …]]`, a missing page (`page == 0`), and a single-bracket form when a page tag is present.
    public static func parse(_ raw: String, isComplete: Bool) -> ParsedAnswer {
        let split = splitMemory(raw, isComplete: isComplete)
        let memory = split.bodies.flatMap(parseMemory)
        let capped = Array(memory.prefix(AnswerMarkup.maxMemoryNotesPerAnswer))
        return ParsedAnswer(segments: parseSegments(split.visible, isComplete: isComplete), memory: capped)
    }

    /// The raw answer without its memory block(s): what goes back to the model as history.
    public static func strippingMemory(_ raw: String) -> String {
        splitMemory(raw, isComplete: true).visible.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Memory block

    private static let openPattern = "<\\s*memory\\s*>"
    private static let closePattern = "<\\s*/\\s*memory\\s*>"

    private static func splitMemory(_ raw: String, isComplete: Bool) -> (visible: String, bodies: [String]) {
        var visible = ""
        var bodies: [String] = []
        var rest = Substring(raw)
        while let open = rest.range(of: openPattern, options: [.regularExpression, .caseInsensitive]) {
            visible += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            if let close = afterOpen.range(of: closePattern, options: [.regularExpression, .caseInsensitive]) {
                bodies.append(String(afterOpen[..<close.lowerBound]))
                rest = afterOpen[close.upperBound...]
            } else {
                // Still being written (hidden), or the model never closed it (use what is there).
                if isComplete { bodies.append(String(afterOpen)) }
                rest = ""
            }
        }
        visible += rest
        if !isComplete { visible = droppingPartialMemoryTag(visible) }
        return (visible, bodies)
    }

    /// "…answer.\n<mem" at the end of a stream: hide the beginning of the tag.
    private static func droppingPartialMemoryTag(_ text: String) -> String {
        guard let lt = text.lastIndex(of: "<"), text.distance(from: lt, to: text.endIndex) <= 12 else { return text }
        let tail = text[lt...].lowercased().filter { !$0.isWhitespace }
        return AnswerMarkup.memoryOpen.hasPrefix(tail) ? String(text[..<lt]) : text
    }

    private static func parseMemory(_ body: String) -> [MemoryNote] {
        var notes: [MemoryNote] = []
        for line in body.split(whereSeparator: \.isNewline) {
            var s = line.trimmingCharacters(in: .whitespaces)
            if let bullet = s.range(of: "^(?:[-*•·–—]|\\d+[.)])\\s*", options: .regularExpression) { s.removeSubrange(bullet) }
            var document: DocumentHandle?
            var page: Int?
            if let m = tagRegexMemory.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let tag = Tag(match: m, in: s) {
                document = tag.document
                page = tag.page
                s = String(s[s.index(s.startIndex, offsetBy: m.range.length)...])
            }
            s = s.trimmingCharacters(in: .whitespaces)
            let lower = s.lowercased()
            guard !s.isEmpty, !["none", "n/a", "无", "（无）", "(none)"].contains(lower) else { continue }
            if s.count > AnswerMarkup.maxMemoryNoteChars { s = String(s.prefix(AnswerMarkup.maxMemoryNoteChars - 1)) + "…" }
            notes.append(MemoryNote(text: s, document: document, page: page))
        }
        return notes
    }

    // MARK: Page tags

    private struct Tag {
        var document: DocumentHandle?
        var page: Int?

        /// Groups: 1 = D<n>, 2 = p.<n>, 3 = 第<n>页. At least one must be present.
        init?(match m: NSTextCheckingResult, in s: String) {
            func group(_ i: Int) -> String? {
                let r = m.range(at: i)
                guard r.location != NSNotFound, let rr = Range(r, in: s) else { return nil }
                return String(s[rr])
            }
            document = group(1).flatMap { DocumentHandle(token: $0) }
            page = (group(2) ?? group(3)).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            if document == nil, page == nil { return nil }
        }
    }

    private static let tagCore = "(?:(D\\d+)\\s*[,，]?\\s*)?(?:(?:p(?:age)?\\s*\\.?\\s*(\\d+))|(?:第\\s*(\\d+)\\s*[页頁]))?"
    /// `p.12:` / `D2 p.3：` / `第12页:` at the start of a quote.
    private static let tagRegexQuote = try! NSRegularExpression(pattern: "^\\s*" + tagCore + "\\s*[:：]\\s*", options: [.caseInsensitive])
    /// `[p.12]` / `[D2 p.3]` / `【第3页】` at the start of a memory line.
    private static let tagRegexMemory = try! NSRegularExpression(pattern: "^[\\[【［]\\s*" + tagCore + "\\s*[\\]】］]\\s*", options: [.caseInsensitive])
    /// A single-bracket opener that may still turn into a tag: `[`, `[D`, `[p.1`, `[第1`.
    private static let partialTag = try! NSRegularExpression(pattern: "^\\s*(?:d\\d*\\s*[,，]?\\s*)?(?:p(?:a(?:g(?:e)?)?)?\\s*\\.?\\s*\\d*|第\\s*\\d*\\s*[页頁]?)?\\s*$", options: [.caseInsensitive])

    // MARK: Segments

    private static func isOpener(_ c: Character) -> Bool { c == "[" || c == "［" || c == "【" }
    private static func isCloser(_ c: Character) -> Bool { c == "]" || c == "］" || c == "】" }

    private static func parseSegments(_ text: String, isComplete: Bool) -> [AnswerSegment] {
        let chars = Array(text)
        let n = chars.count
        var segments: [AnswerSegment] = []
        var buffer = ""

        func flush() {
            if !buffer.isEmpty { segments.append(.text(buffer)); buffer = "" }
        }

        var i = 0
        while i < n {
            let c = chars[i]
            guard isOpener(c) else { buffer.append(c); i += 1; continue }

            let double = i + 1 < n && isOpener(chars[i + 1])
            let start = i + (double ? 2 : 1)

            if let (contentEnd, after) = findClose(chars, from: start, double: double) {
                let content = String(chars[start..<contentEnd])
                if let quote = makeQuote(content, requireTag: !double) {
                    flush()
                    segments.append(.quote(quote, match: nil))
                    i = after
                } else if double {
                    i = after // "[[ ]]": nothing to show
                } else {
                    buffer.append(c); i += 1 // ordinary "[1]" or a Markdown link
                }
                continue
            }

            // No closing bracket (yet).
            let tail = String(chars[min(start, n)...])
            if !isComplete {
                if double || start >= n || couldBecomeQuote(tail) { break } // still being written: hide it
                buffer.append(c); i += 1
            } else {
                // Stream ended inside a marker: show what was written, without the brackets.
                if double { i = start } else { buffer.append(c); i += 1 }
            }
        }
        flush()
        return trimmed(segments)
    }

    /// Index of the end of the content and the index after the closing brackets.
    private static func findClose(_ chars: [Character], from start: Int, double: Bool) -> (Int, Int)? {
        let limit = min(chars.count, start + (double ? 1_200 : 600))
        var j = start
        while j < limit {
            if !double, chars[j] == "\n" { return nil }
            if isCloser(chars[j]) {
                if !double { return (j, j + 1) }
                if j + 1 < chars.count, isCloser(chars[j + 1]) { return (j, j + 2) }
            }
            j += 1
        }
        return nil
    }

    /// Single-bracket text that, so far, looks like the start of `[p.12: …`.
    private static func couldBecomeQuote(_ tail: String) -> Bool {
        if tail.contains("\n") { return false }
        if tagRegexQuote.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)).map({ Tag(match: $0, in: tail) != nil }) == true {
            return true
        }
        guard tail.count <= 24 else { return false }
        return partialTag.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) != nil
    }

    private static func makeQuote(_ content: String, requireTag: Bool) -> QuoteMark? {
        var body = content
        var tag: Tag?
        if let m = tagRegexQuote.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
           let t = Tag(match: m, in: content) {
            tag = t
            body = String(content[content.index(content.startIndex, offsetBy: m.range.length)...])
        }
        if requireTag, tag == nil { return nil }
        let text = cleaned(body)
        guard !text.isEmpty else { return nil }
        return QuoteMark(text: text, page: tag?.page ?? 0, document: tag?.document)
    }

    /// One line, no wrapping quote marks.
    private static func cleaned(_ s: String) -> String {
        var t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let pairs: [(Character, Character)] = [("“", "”"), ("\"", "\""), ("「", "」"), ("『", "』"), ("‘", "’"), ("《", "》")]
        for (open, close) in pairs where t.count >= 2 && t.first == open && t.last == close {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            break
        }
        return t
    }

    /// No trailing whitespace at the very end; drops empty text pieces.
    private static func trimmed(_ segments: [AnswerSegment]) -> [AnswerSegment] {
        var out = segments
        if case .text(let t)? = out.last {
            let end = t.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if end.isEmpty { out.removeLast() } else { out[out.count - 1] = .text(end) }
        }
        return out
    }
}
