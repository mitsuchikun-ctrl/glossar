import Foundation
import Testing
@testable import ReaderCore

@Suite struct NotesTests {
    let date = Date(timeIntervalSince1970: 0)

    func note(path: String? = "/Users/me/Docs/Report 2025.pdf", page: Int? = 11, quote: String? = "Exports rose 45%",
              question: String? = "Why so high?", answer: String = "The report links it to new markets.") -> SavedNote {
        SavedNote(documentName: "Report 2025.pdf", documentPath: path, pageIndex: page, quote: quote,
                  question: question, answer: answer, savedAt: date)
    }

    @Test func noteFormat() {
        let md = NotesMarkdown.note(note())
        #expect(md == """
        ## p.12 \u{00B7} Exports rose 45%
        > Exports rose 45%
        **Q:** Why so high?
        **A:** The report links it to new markets.

        [Open at page 12](glossar://open?file=/Users/me/Docs/Report%202025.pdf&page=12)

        """)
    }

    @Test func documentHasTitleAndEveryNote() {
        let md = NotesMarkdown.document([note(), note(page: 2, quote: "Second")], title: "Report 2025.pdf")
        #expect(md.hasPrefix("# Report 2025.pdf\n\n## p.12"))
        #expect(md.contains("## p.3 \u{00B7} Second"))
        #expect(md.components(separatedBy: "glossar://open").count == 3)
    }

    @Test func multiLineQuoteAndNoPage() {
        let md = NotesMarkdown.note(note(page: nil, quote: "line one\nline two", question: nil))
        #expect(md.hasPrefix("## line one line two\n> line one\n> line two\n**A:**"))
        #expect(!md.contains("**Q:**"))
        #expect(md.contains("[Open document](glossar://open?file="))
        #expect(!md.contains("&page="))
    }

    @Test func noPathNoLink() {
        #expect(!NotesMarkdown.note(note(path: nil)).contains("glossar://"))
    }

    @Test func linkEncodingChineseAndSpecials() throws {
        let path = "/Users/me/报告 (终版)&v2#1.pdf"
        let link = try #require(NotesMarkdown.openLink(path: path, pageIndex: 0))
        #expect(link == "glossar://open?file=/Users/me/%E6%8A%A5%E5%91%8A%20%28%E7%BB%88%E7%89%88%29%26v2%231.pdf&page=1")
        #expect(!link.contains(" ") && !link.contains(")"))
        let url = try #require(URL(string: link))
        let parsed = try #require(NotesMarkdown.parseOpenLink(url))
        #expect(parsed.path == path)
        #expect(parsed.pageIndex == 0)
    }

    @Test func parseRejectsOtherLinks() {
        #expect(NotesMarkdown.parseOpenLink(URL(string: "glossar://web?url=x")!) == nil)
        #expect(NotesMarkdown.parseOpenLink(URL(string: "https://open?file=/a")!) == nil)
    }

    @Test func longQuoteHeadingIsShortened() {
        let long = String(repeating: "word ", count: 30)
        let heading = NotesMarkdown.note(note(quote: long)).split(separator: "\n")[0]
        #expect(heading.hasSuffix("\u{2026}"))
        #expect(heading.count < 70)
    }

    @Test func vocabularyFormat() {
        let md = NotesMarkdown.vocabulary([
            VocabularyEntry(term: "headwind", meaning: "A force that slows progress.",
                            sentence: "Prices faced a headwind in May.", documentName: "Report.pdf", savedAt: date),
            VocabularyEntry(term: "装车量", meaning: "装到车上的电池量。", sentence: nil, documentName: nil, savedAt: date),
        ])
        #expect(md == """
        # Vocabulary

        ## headwind
        A force that slows progress.

        > Prices faced a headwind in May.

        *Report.pdf*

        ## 装车量
        装到车上的电池量。

        """)
    }

    @Test func vocabularyTerms() {
        #expect(NoteRules.isVocabularyTerm("headwind"))
        #expect(NoteRules.isVocabularyTerm("take into account"))
        #expect(!NoteRules.isVocabularyTerm("one two three four five"))
        #expect(NoteRules.isVocabularyTerm("动力电池装车量"))
        #expect(!NoteRules.isVocabularyTerm("国内新能源乘用车动力电池装车量同比增长"))
        #expect(!NoteRules.isVocabularyTerm("  "))
    }

    @Test func firstSentenceAndContext() {
        #expect(NoteRules.firstSentence("**Headwind** means a force against you. It is used for markets.")
                == "Headwind means a force against you.")
        #expect(NoteRules.firstSentence("## 含义\n逆风，指阻力。常用于市场。") == "逆风，指阻力。")
        #expect(NoteRules.firstSentence("Version 2.5 is out") == "Version 2.5 is out")
        let page = "Sales grew. Prices faced a\nheadwind in May. Then they rose."
        #expect(NoteRules.sentence(containing: "headwind", in: page) == "Prices faced a headwind in May.")
        #expect(NoteRules.sentence(containing: "tailwind", in: page) == nil)
    }

    @Test func savedQuoteFoundAcrossLineBreaks() {
        let page = "Global EV battery installations reached\n1,187 GWh in 2025."
        let r = NoteRules.range(of: "installations reached 1,187 GWh", inPage: page)
        #expect(r != nil)
    }

    @Test func strayThinkTagsAreCleanedFromStoredNotes() {
        #expect(NoteRules.strippingStrayThinkTags("</think>\n\nThe answer.") == "The answer.")
        #expect(NoteRules.strippingStrayThinkTags("<think>The answer.</think>") == "The answer.")
        let old = note(answer: "</think>\nThe report links it to new markets.")
        #expect(NoteRules.cleaned(old)?.answer == "The report links it to new markets.")
        #expect(NoteRules.cleaned(old)?.id == old.id)
        #expect(NoteRules.cleaned(note()) == nil) // already clean: nothing to rewrite
        #expect(NoteRules.cleaned(note(answer: "</think>")) == nil) // never empties a note
    }

    @Test func notesFileIgnoresCase() {
        #expect(NoteRules.fileStem("Report 2025.pdf") == "Report 2025")
        #expect(NoteRules.fileStem("a/b:c.pdf") == "a-b-c")
        #expect(NoteRules.fileStem(".pdf") == "Notes" || NoteRules.fileStem(".pdf").hasPrefix("-"))
        #expect(NoteRules.sharesNotesFile("Report.pdf", "report.pdf"))
        #expect(NoteRules.sharesNotesFile("Report.pdf", "REPORT.epub"))
        #expect(!NoteRules.sharesNotesFile("Report.pdf", "Report 2.pdf"))
    }
}
