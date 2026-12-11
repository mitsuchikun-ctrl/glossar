import Foundation

// OWNER: Stage 6 Worker 1 (Notes). Pure helpers for saving notes and vocabulary (tested in NotesTests).

public enum NoteRules {
    /// A quote short enough to be a word or phrase for `Vocabulary.md`: at most 4 words, or at most 12 CJK characters.
    public static func isVocabularyTerm(_ quote: String) -> Bool {
        let t = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isNewline) else { return false }
        let cjk = t.unicodeScalars.filter(isCJK).count
        if cjk > 0 { return cjk <= 12 && t.count <= 16 }
        return t.split(whereSeparator: \.isWhitespace).count <= 4 && t.count <= 60
    }

    /// The first sentence of an answer, without Markdown emphasis and heading marks (the meaning in `Vocabulary.md`).
    public static func firstSentence(_ answer: String) -> String {
        let plain = answer
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.allSatisfy { "-*>_".contains($0) } } ?? ""
        var line = plain
        while let first = line.first, "#>-* ".contains(first) { line.removeFirst() }
        line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        if let end = sentenceEnd(in: line) { return String(line[...end]).trimmingCharacters(in: .whitespaces) }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The sentence of `text` that contains `term` (case-insensitive, line breaks folded), or nil.
    public static func sentence(containing term: String, in text: String) -> String? {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
        guard let hit = flat.range(of: term.trimmingCharacters(in: .whitespacesAndNewlines),
                                   options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        var start = hit.lowerBound
        while start > flat.startIndex {
            let prev = flat.index(before: start)
            if isTerminator(flat[prev]) { break }
            start = prev
        }
        var end = hit.upperBound
        while end < flat.endIndex {
            let c = flat[end]
            end = flat.index(after: end)
            if isTerminator(c) { break }
        }
        let s = flat[start..<end].trimmingCharacters(in: .whitespaces)
        guard s.count <= 400 else { return nil }
        return s.isEmpty ? nil : s
    }

    /// Where a saved quote sits in a page's text (tolerant of whitespace, hyphenation and ligatures), for the
    /// saved highlights.
    public static func range(of quote: String, inPage text: String) -> NSRange? {
        TextMatcher.rangeAllowingPartial(of: quote, in: text)
    }

    /// Answers saved before the reasoning fix can start or end with a lone `<think>` / `</think>` tag: drop it
    /// (same rule as `ChatMessage.strippingStrayThinkTags`).
    public static func strippingStrayThinkTags(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in ["<think>", "</think>"] {
            while out.hasPrefix(tag) { out = String(out.dropFirst(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            while out.hasSuffix(tag) { out = String(out.dropLast(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return out
    }

    /// A stored note with its stray think tags removed; nil when it was already clean.
    public static func cleaned(_ note: SavedNote) -> SavedNote? {
        let answer = strippingStrayThinkTags(note.answer)
        guard !answer.isEmpty, answer != note.answer.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        var copy = note
        copy.answer = answer
        return copy
    }

    /// "Report 2025.pdf" → "Report 2025"; characters Finder can't use in a name become "-".
    public static func fileStem(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let cleaned = stem.map { "/:\\".contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = cleaned.hasPrefix(".") ? "-" + cleaned.dropFirst() : cleaned
        return safe.isEmpty ? "Notes" : String(safe.prefix(120))
    }

    /// Two documents whose notes go into the same `.md` file. Compared without case: on the usual (case-insensitive)
    /// Mac disk "Report.pdf" and "report.pdf" map to one file.
    public static func sharesNotesFile(_ a: String, _ b: String) -> Bool {
        fileStem(a).caseInsensitiveCompare(fileStem(b)) == .orderedSame
    }

    private static func isTerminator(_ c: Character) -> Bool { ".!?。！？".contains(c) }

    private static func sentenceEnd(in s: String) -> String.Index? {
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if "。！？".contains(c) { return i }
            if ".!?".contains(c) {
                let next = s.index(after: i)
                if next == s.endIndex || s[next] == " " { return i }
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static func isCJK(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: true
        default: false
        }
    }
}
