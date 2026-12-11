import Foundation

/// Text folded for comparison: lower-case letters and digits only, with compatibility forms
/// (ligatures, full-width letters and digits) unfolded and accents, whitespace, punctuation,
/// hyphens and quote marks dropped. Each folded character remembers where it came from in the
/// original text (UTF-16 offsets), so a match can be turned back into a range for `PDFPage`.
struct FoldedText: Sendable {
    private(set) var scalars: [UInt32] = []
    private var starts: [Int] = []
    private var ends: [Int] = []

    init(_ text: String) {
        scalars.reserveCapacity(text.utf16.count)
        starts.reserveCapacity(text.utf16.count)
        ends.reserveCapacity(text.utf16.count)
        var offset = 0
        for s in text.unicodeScalars {
            let next = offset + s.utf16.count
            Self.fold(s) { folded in
                scalars.append(folded)
                starts.append(offset)
                ends.append(next)
            }
            offset = next
        }
    }

    var count: Int { scalars.count }

    /// UTF-16 range in the original text covering folded characters `from..<to`.
    func range(from: Int, to: Int) -> NSRange {
        NSRange(location: starts[from], length: ends[to - 1] - starts[from])
    }

    /// Folded form of a needle (same rules as the text it is searched in).
    static func fold(_ text: String) -> [UInt32] {
        var out: [UInt32] = []
        for s in text.unicodeScalars { fold(s) { out.append($0) } }
        return out
    }

    private static func fold(_ s: Unicode.Scalar, _ emit: (UInt32) -> Void) {
        if s.value < 0x80 {
            switch s.value {
            case 0x30...0x39, 0x61...0x7A: emit(s.value)
            case 0x41...0x5A: emit(s.value + 32)
            default: break
            }
            return
        }
        for d in String(s).decomposedStringWithCompatibilityMapping.unicodeScalars {
            switch d.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                for l in d.properties.lowercaseMapping.unicodeScalars { emit(l.value) }
            default: break
            }
        }
    }

    /// First index at or after `from` where `needle` occurs.
    func firstIndex(of needle: [UInt32], from: Int = 0) -> Int? {
        let n = needle.count
        guard n > 0, from >= 0, count - from >= n else { return nil }
        let first = needle[0]
        var i = from
        let last = count - n
        while i <= last {
            if scalars[i] == first {
                var j = 1
                while j < n, scalars[i + j] == needle[j] { j += 1 }
                if j == n { return i }
            }
            i += 1
        }
        return nil
    }
}

enum TextMatcher {
    /// A quote shorter than this (after folding) is too weak to verify.
    static let minFoldedLength = 3

    /// Pieces of a quote the model abbreviated with "…" / "...", folded; empty pieces dropped.
    static func foldedParts(of quote: String) -> [[UInt32]] {
        let unified = quote.replacingOccurrences(of: "...", with: "…")
        let parts = unified.split(separator: "…").map { FoldedText.fold(String($0)) }.filter { !$0.isEmpty }
        return parts.reduce(0) { $0 + $1.count } >= minFoldedLength ? parts : []
    }

    /// Range of the quote in the original text: all pieces in order, first piece's start to last piece's end.
    static func locate(parts: [[UInt32]], in text: FoldedText) -> NSRange? {
        guard let firstPart = parts.first, let start = text.firstIndex(of: firstPart) else { return nil }
        var end = start + firstPart.count
        for part in parts.dropFirst() {
            guard let i = text.firstIndex(of: part, from: end) else { return nil }
            end = i + part.count
        }
        return text.range(from: start, to: end)
    }

    /// Range of `quote` in `page`, tolerant of whitespace, punctuation, ligatures and full-width forms.
    static func range(of quote: String, in page: String) -> NSRange? {
        let parts = foldedParts(of: quote)
        guard !parts.isEmpty else { return nil }
        return locate(parts: parts, in: FoldedText(page))
    }

    /// Like `range(of:in:)`, but when the whole quote isn't there (it runs across a page break) the
    /// start of the quote is used and the range is as long as the quote.
    static func rangeAllowingPartial(of quote: String, in page: String) -> NSRange? {
        if let r = range(of: quote, in: page) { return r }
        let folded = FoldedText.fold(quote)
        guard folded.count > 20 else { return nil }
        let text = FoldedText(page)
        guard let i = text.firstIndex(of: Array(folded.prefix(20))) else { return nil }
        let to = min(text.count, i + folded.count)
        return text.range(from: i, to: to)
    }
}
