import Foundation
import Testing
@testable import ReaderCore

@Suite struct ShareTests {
    let path = "/Users/me/Reports/CPCA Nov & Dec+.pdf"

    @Test func glossarLinkEncodesPathAndPage() throws {
        let url = try #require(GlossarLink.open(path: path, page: 12))
        #expect(url.scheme == "glossar" && url.host == "open")
        let c = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(c.queryItems?.first { $0.name == "file" }?.value == path)
        #expect(c.queryItems?.first { $0.name == "page" }?.value == "12")
        #expect(!url.absoluteString.contains(" ") && url.absoluteString.contains("%2B"))
    }

    @Test func answerBodyLinksOwnQuotesAndKeepsOthersPlain() {
        let parsed = ParsedAnswer(segments: [
            .text("Exports grew: "),
            .quote(QuoteMark(text: "30.2万辆", page: 12, document: nil),
                   match: QuoteMatch(document: DocumentHandle(1), pageIndex: 11, location: 0, length: 5)),
            .text(" and "),
            .quote(QuoteMark(text: "76.5 GWh", page: 3, document: DocumentHandle(2)),
                   match: QuoteMatch(document: DocumentHandle(2), pageIndex: 2, location: 0, length: 8)),
            .text(" but "),
            .quote(QuoteMark(text: "not found", page: 4, document: nil), match: nil),
        ], memory: [])
        let body = ShareMarkdown.answerBody(parsed, documentPath: path)
        let link = GlossarLink.open(path: path, page: 12)!.absoluteString
        #expect(body == "Exports grew: [\u{201C}30.2万辆\u{201D} (p.12)](\(link)) and \u{201C}76.5 GWh\u{201D} (D2 p.3) but \u{201C}not found\u{201D} (p.4)")
        #expect(!ShareMarkdown.answerBody(parsed, documentPath: nil).contains("glossar://"))
    }

    @Test func singleAnswerHasTitleQuestionBlockquoteAndBody() {
        let a = SharedAnswer(question: "Why so high?", quote: "line one\nline two", quotePage: 12, body: "Because **demand**.")
        let md = ShareMarkdown.single(a, documentName: "Report.pdf", documentPath: nil)
        #expect(md == "# Report.pdf\n\n## Why so high?\n\n> line one\n> line two\n> \u{2014} p.12\n\nBecause **demand**.\n")
        let linked = ShareMarkdown.blockquote("x", page: 2, documentPath: path)
        #expect(linked.hasPrefix("> x\n> \u{2014} [p.2](glossar://open?"))
    }

    @Test func quotesAreDedupedAndInPageOrder() {
        let md = ShareMarkdown.quotes([SharedQuote(text: "b", page: 5), SharedQuote(text: "a", page: 2),
                                       SharedQuote(text: "b", page: 5)], heading: "Highlights", documentPath: nil)
        #expect(md == "## Highlights\n\n> a\n> \u{2014} p.2\n\n> b\n> \u{2014} p.5")
        #expect(ShareMarkdown.quotes([], heading: "H", documentPath: nil).isEmpty)
    }

    @Test func sectionDemotesTitledPartAndLeavesCodeAlone() {
        let notes = "# Report\n\n## p.12 · Exports\n\n```\n# not a heading\n```"
        #expect(ShareMarkdown.section(notes, heading: "Notes") == "## Notes\n\n### p.12 · Exports\n\n```\n# not a heading\n```")
        #expect(ShareMarkdown.section("- word: meaning", heading: "Vocabulary") == "## Vocabulary\n\n- word: meaning")
        #expect(ShareMarkdown.section("  ", heading: "X").isEmpty)
        #expect(ShareMarkdown.document(title: "Doc", parts: ["", "## A\n\ntext"]) == "# Doc\n\n## A\n\ntext\n")
    }

    @Test func visualsAreReplacedInParserOrder() {
        let md = "Intro\n\n```chart\n{\"a\":1}\n```\n\n```swift\nlet x = 1\n```\n\n```chart\n\n```\n\n```mermaid\nflowchart LR\nA --> B\n```"
        let visuals = ShareMarkdown.visuals(in: md)
        #expect(visuals.map(\.kind) == [.chart, .mermaid])
        let out = ShareMarkdown.replacingVisuals(in: md) { i, kind in i == 0 ? "![Chart](img/\(kind.rawValue).png)" : nil }
        #expect(out == "Intro\n\n![Chart](img/chart.png)\n\n```swift\nlet x = 1\n```\n\n```chart\n\n```\n\n```mermaid\nflowchart LR\nA --> B\n```")
    }

    @Test func imageLinkAndFileNamesAreSafe() {
        #expect(ShareMarkdown.imageLink(alt: "Chart", relativePath: "My Doc images/picture 1.png")
                == "![Chart](My%20Doc%20images/picture%201.png)")
        #expect(ShareMarkdown.fileBaseName("CPCA: Nov/Dec.pdf") == "CPCA- Nov-Dec")
        #expect(ShareMarkdown.fileBaseName(" / ") == "-" && ShareMarkdown.fileBaseName("...") == "Glossar")
    }

    @Test func suggestedNameDropsDocumentExtension() {
        #expect(ShareMarkdown.suggestedFileBase(documentName: "Sample.pdf", question: "What is LFP?") == "Sample \u{2014} What is LFP?")
        #expect(ShareMarkdown.suggestedFileBase(documentName: "Sample.pdf", question: "Why e.g. 45%.") == "Sample \u{2014} Why e.g. 45%")
        #expect(ShareMarkdown.suggestedFileBase(documentName: "Sample.pdf", question: "a/b\nc") == "Sample \u{2014} a-b c")
        #expect(ShareMarkdown.suggestedFileBase(documentName: "Sample.pdf", question: nil) == "Sample")
        #expect(ShareMarkdown.suggestedFileBase(documentName: "Sample.pdf", question: "  ") == "Sample")
    }

    @Test func appendingAddsTitleOnceThenRules() {
        let first = ShareMarkdown.appending("## Q1\n\nA1", to: nil, title: "Report")
        #expect(first == "# Report\n\n## Q1\n\nA1\n")
        #expect(ShareMarkdown.appending("## Q2\n\nA2", to: first, title: "Report") == "# Report\n\n## Q1\n\nA1\n\n---\n\n## Q2\n\nA2\n")
    }

    @Test func htmlHasCleanStructure() {
        let md = "# Doc\n\nSome **bold** and [p.2](glossar://open?file=%2Fa&page=2) <x>\n\n> quoted\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```chart\n{}\n```"
        let html = ShareHTML.render(md, images: [0: "data:image/png;base64,AAA"])
        #expect(html.contains("<h1>Doc</h1>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<a href=\"glossar://open?file=%2Fa&amp;page=2\">p.2</a>"))
        #expect(html.contains("&lt;x&gt;"))
        #expect(html.contains("<blockquote><p>quoted</p></blockquote>"))
        #expect(html.contains("<ul><li>one</li><li>two</li></ul>"))
        #expect(html.contains("<th>A</th>") && html.contains("<td>2</td>"))
        #expect(html.contains("<img src=\"data:image/png;base64,AAA\">"))
        #expect(!ShareHTML.render(md, images: [:]).contains("<img"))
    }
}
