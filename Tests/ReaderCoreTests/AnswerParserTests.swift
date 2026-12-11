import Foundation
import Testing
@testable import ReaderCore

@Suite struct AnswerParserTests {
    func quotes(_ a: ParsedAnswer) -> [QuoteMark] {
        a.segments.compactMap { if case .quote(let q, _) = $0 { q } else { nil } }
    }
    func texts(_ a: ParsedAnswer) -> [String] {
        a.segments.compactMap { if case .text(let t) = $0 { t } else { nil } }
    }

    @Test func plainTextIsOneSegment() {
        let a = AnswerParser.parse("Hello **world**", isComplete: true)
        #expect(a.segments == [.text("Hello **world**")] && a.memory.isEmpty)
    }

    @Test func quoteAndTextSegments() {
        let a = AnswerParser.parse("It says [[p.12: Installations reached 1,187 GWh.]] in total.", isComplete: true)
        #expect(a.segments == [.text("It says "), .quote(QuoteMark(text: "Installations reached 1,187 GWh.", page: 12, document: nil), match: nil),
                               .text(" in total.")])
    }

    @Test func otherDocumentQuote() {
        let a = AnswerParser.parse("[[D2 p.3: Nov installs 76.5 GWh]]", isComplete: true)
        #expect(quotes(a) == [QuoteMark(text: "Nov installs 76.5 GWh", page: 3, document: DocumentHandle(2))])
    }

    @Test(arguments: [
        ("[[ p.12 : exact words ]]", 12),
        ("[[P. 12: exact words]]", 12),
        ("[[p12: exact words]]", 12),
        ("[[page 12: exact words]]", 12),
        ("[[p 12: exact words]]", 12),
        ("【【p.12：exact words】】", 12),
        ("【p.12：exact words】", 12),
        ("［［p.12：exact words］］", 12),
        ("[[第12页：exact words]]", 12),
        ("[[第 12 页: exact words]]", 12),
        ("[p.12: exact words]", 12),
        ("[[p.12: “exact words”]]", 12),
        ("[[exact words]]", 0),
    ])
    func sloppyFormats(raw: String, page: Int) {
        let q = quotes(AnswerParser.parse(raw, isComplete: true))
        #expect(q == [QuoteMark(text: "exact words", page: page, document: nil)])
    }

    @Test func sloppyOtherDocumentTags() {
        #expect(quotes(AnswerParser.parse("[[ d2, p. 4 : x y z ]]", isComplete: true)).first == QuoteMark(text: "x y z", page: 4, document: DocumentHandle(2)))
        #expect(quotes(AnswerParser.parse("[[D3: x y z]]", isComplete: true)).first == QuoteMark(text: "x y z", page: 0, document: DocumentHandle(3)))
    }

    @Test func multiLineQuoteCollapsesWhitespace() {
        let q = quotes(AnswerParser.parse("[[p.1: first line\n second   line]]", isComplete: true))
        #expect(q.first?.text == "first line second line")
    }

    @Test func ordinaryBracketsStayText() {
        let raw = "See [1] and [link](https://example.com) and 【注】 and [Note: this]."
        #expect(AnswerParser.parse(raw, isComplete: true).segments == [.text(raw)])
    }

    @Test func memoryBlockIsStrippedAndParsed() {
        let raw = "Answer.\n\n<memory>\n- [p.12] CPCA Nov NEV retail: 1.32 M units\n- [D2 p.3] CABIA installs 76.5 GWh\n- User concluded both agree\n</memory>"
        let a = AnswerParser.parse(raw, isComplete: true)
        #expect(a.segments == [.text("Answer.")])
        #expect(a.memory.map(\.text) == ["CPCA Nov NEV retail: 1.32 M units", "CABIA installs 76.5 GWh", "User concluded both agree"])
        #expect(a.memory.map(\.page) == [12, 3, nil])
        #expect(a.memory.map(\.document) == [nil, DocumentHandle(2), nil])
    }

    @Test func memoryIsCappedAndTolerant() {
        let long = String(repeating: "x", count: 400)
        let raw = "A\n<memory>\n* 【第5页】 ok one\n• " + long + "\n- none\n3. third\n- fourth\n</Memory>"
        let m = AnswerParser.parse(raw, isComplete: true).memory
        #expect(m.count == 3)
        #expect(m[0].text == "ok one" && m[0].page == 5)
        #expect(m[1].text.count == AnswerMarkup.maxMemoryNoteChars)
        #expect(m[2].text == "third")
    }

    @Test func unclosedMemoryUsedWhenComplete() {
        let a = AnswerParser.parse("Hi\n<memory>\n- [p.1] a fact", isComplete: true)
        #expect(a.segments == [.text("Hi")] && a.memory.map(\.text) == ["a fact"])
    }

    // MARK: Streaming

    @Test func everyPrefixOfAStreamHidesRawMarkup() {
        let full = "Answer first [[p.12: Installations reached 1,187 GWh.]] and more 【p.3：第二句】 end.\n\n<memory>\n- [p.12] fact\n</memory>"
        for n in 0...full.count {
            let partial = String(full.prefix(n))
            let a = AnswerParser.parse(partial, isComplete: false)
            let shown = a.segments.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
            #expect(!shown.contains("[[") && !shown.contains("【") && !shown.contains("<mem") && !shown.contains("<") && !shown.contains("[p."),
                    "leaked at \(n): \(partial.suffix(30))")
        }
    }

    @Test func partialQuoteAppearsOnlyWhenClosed() {
        #expect(quotes(AnswerParser.parse("A [[p.1: half writ", isComplete: false)).isEmpty)
        #expect(quotes(AnswerParser.parse("A [[p.1: half writ]", isComplete: false)).isEmpty)
        #expect(quotes(AnswerParser.parse("A [[p.1: half writ]]", isComplete: false)).count == 1)
        #expect(texts(AnswerParser.parse("A [[p.1: half", isComplete: false)) == ["A"])
    }

    @Test func singleBracketIsHeldOnlyWhileItCouldBeAQuote() {
        #expect(texts(AnswerParser.parse("See [", isComplete: false)) == ["See"])
        #expect(texts(AnswerParser.parse("See [p.1: ab", isComplete: false)) == ["See"])
        #expect(texts(AnswerParser.parse("See [1", isComplete: false)) == ["See [1"])
        #expect(texts(AnswerParser.parse("A list [some words go here", isComplete: false)) == ["A list [some words go here"])
    }

    @Test func memoryOpenHiddenAndNotesAppearOnClose() {
        let open = AnswerParser.parse("Done.\n<memory>\n- [p.1] partial", isComplete: false)
        #expect(open.segments == [.text("Done.")] && open.memory.isEmpty)
        let partialTag = AnswerParser.parse("Done.\n<mem", isComplete: false)
        #expect(partialTag.segments == [.text("Done.")])
        let closed = AnswerParser.parse("Done.\n<memory>\n- [p.1] fact\n</memory>", isComplete: false)
        #expect(closed.memory.count == 1)
    }

    @Test func lessThanInTextIsKept() {
        #expect(AnswerParser.parse("x < y and a<b", isComplete: false).segments == [.text("x < y and a<b")])
    }

    @Test func incompleteMarkerAtEndOfFinishedStream() {
        let a = AnswerParser.parse("Cut off [[p.1: the quote never clo", isComplete: true)
        #expect(quotes(a).isEmpty)
        #expect(!texts(a).joined().contains("[["))
    }

    @Test func strippingMemoryForHistory() {
        #expect(AnswerParser.strippingMemory("Answer [[p.1: q q q]].\n<memory>\n- a\n</memory>\n") == "Answer [[p.1: q q q]].")
    }

    // MARK: Markdown

    @Test func markdownLinksVerifiedQuotesOnly() {
        var a = AnswerParser.parse("See [[p.2: some *quoted* words]] and [[p.9: invented words here]].", isComplete: true)
        a.segments[1] = .quote(QuoteMark(text: "some *quoted* words", page: 2, document: nil),
                               match: QuoteMatch(document: DocumentHandle(1), pageIndex: 3, location: 5, length: 10))
        let md = a.markdown()
        #expect(md == "See [\u{201C}some \\*quoted\\* words\u{201D} (p.4)](aireader-quote:1) and \u{201C}invented words here\u{201D} (p.9).")
        #expect(QuoteLink.segmentIndex(from: URL(string: "aireader-quote:1")!) == 1)
    }
}
