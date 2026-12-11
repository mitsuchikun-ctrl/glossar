import Foundation

/// A keyword index over the pages of one document (BM25). Pure and `Sendable`; built off the main thread.
/// CJK text is indexed as character bigrams (a lone CJK character as itself); everything else as lowercase words.
public struct PageIndex: Sendable {
    public struct Hit: Sendable, Equatable {
        public var page: Int
        public var score: Double
    }

    private struct Posting: Sendable { var page: Int32; var count: Int32 }

    private var postings: [String: [Posting]] = [:]
    private var lengths: [Int] = []
    private var averageLength = 1.0
    public var pageCount: Int { lengths.count }

    static let k1 = 1.2
    static let b = 0.75

    public init(pages: [String]) {
        lengths = []
        lengths.reserveCapacity(pages.count)
        for (i, text) in pages.enumerated() {
            let terms = Self.terms(text)
            lengths.append(terms.count)
            var counts: [String: Int32] = [:]
            for t in terms { counts[t, default: 0] += 1 }
            for (t, c) in counts { postings[t, default: []].append(Posting(page: Int32(i), count: c)) }
        }
        let total = lengths.reduce(0, +)
        averageLength = pages.isEmpty ? 1 : max(1, Double(total) / Double(pages.count))
    }

    /// Best pages for the query, highest score first (ties: lower page number first). Pages without any query term are never returned.
    public func search(_ query: String, limit: Int = 10, excluding: Set<Int> = []) -> [Hit] {
        let n = Double(lengths.count)
        guard n > 0 else { return [] }
        let weighted = queryTerms(query)
        var scores: [Int: Double] = [:]
        for (term, idf) in weighted {
            guard let list = postings[term] else { continue }
            for p in list {
                let page = Int(p.page)
                if excluding.contains(page) { continue }
                let tf = Double(p.count)
                let norm = Self.k1 * (1 - Self.b + Self.b * Double(lengths[page]) / averageLength)
                scores[page, default: 0] += idf * tf * (Self.k1 + 1) / (tf + norm)
            }
        }
        return scores.map { Hit(page: $0.key, score: $0.value) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.page < $1.page }
            .prefix(limit).map { $0 }
    }

    /// Query terms with their IDF, rarest first, at most `maxQueryTerms`.
    func queryTerms(_ query: String) -> [(term: String, idf: Double)] {
        let n = Double(lengths.count)
        var seen = Set<String>()
        var out: [(String, Double)] = []
        for t in Self.terms(query) where seen.insert(t).inserted {
            guard let df = postings[t]?.count else { continue }
            out.append((t, log(1 + (n - Double(df) + 0.5) / (Double(df) + 0.5))))
        }
        out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        return Array(out.prefix(Self.maxQueryTerms))
    }

    static let maxQueryTerms = 48

    // MARK: Tokenizing

    static let stopwords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "is", "are", "was", "were", "be", "it", "this", "that",
        "with", "as", "by", "at", "from", "what", "which", "who", "how", "why", "does", "do", "did", "not", "can", "has", "have",
    ]

    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x3040...0x30FF, 0xAC00...0xD7AF: true
        default: false
        }
    }

    /// Lowercase words (letters/digits, stopwords dropped) plus bigrams of each CJK run.
    static func terms(_ text: String) -> [String] {
        var out: [String] = []
        var word = String.UnicodeScalarView()
        var cjk: [Unicode.Scalar] = []

        func flushWord() {
            guard !word.isEmpty else { return }
            let w = String(word).lowercased()
            word = String.UnicodeScalarView()
            if w.count > 1 || w.first?.isNumber == true, !stopwords.contains(w) { out.append(w) }
        }
        func flushCJK() {
            guard !cjk.isEmpty else { return }
            if cjk.count == 1 {
                out.append(String(cjk[0]))
            } else {
                for i in 0..<(cjk.count - 1) {
                    var s = String.UnicodeScalarView()
                    s.append(cjk[i]); s.append(cjk[i + 1])
                    out.append(String(s))
                }
            }
            cjk = []
        }
        for s in text.unicodeScalars {
            if isCJK(s) {
                flushWord()
                cjk.append(s)
            } else if s.properties.isAlphabetic || s.properties.numericType != nil {
                flushCJK()
                word.append(s)
            } else {
                flushWord()
                flushCJK()
            }
        }
        flushWord()
        flushCJK()
        return out
    }
}
