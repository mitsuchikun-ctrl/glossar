import Foundation
import PDFKit
import Testing
@testable import ReaderCore

@Suite struct LanguageTests {
    @Test func detection() {
        #expect(Language.detect("Lithium iron phosphate cells") == .english)
        #expect(Language.detect("磷酸铁锂电池占装车量的 81%") == .chinese)
        #expect(Language.detect("Это тест") == .other)
        #expect(Language.detect("12345") == .other)
    }

    @Test func translateTargets() {
        #expect(AppLanguage.chinese.translationTarget(for: "Hello world") == .chinese)
        #expect(AppLanguage.chinese.translationTarget(for: "你好，世界") == .english)
        #expect(AppLanguage.english.translationTarget(for: "Hello world") == .chinese)
        #expect(AppLanguage.english.translationTarget(for: "你好，世界") == .english)
    }

    @Test func quoteCutsAndCounts() {
        let long = QuoteRef(selection: String(repeating: "a ", count: 3_000), pageIndex: 2)
        #expect(long.wasCut)
        #expect(long.text.count == QuoteRef.maxChars)
        let short = QuoteRef(selection: "  hello brave world \n", pageIndex: 0)
        #expect(short.text == "hello brave world" && short.wordCount == 3 && !short.wasCut)
    }
}

@Suite struct ContextBuilderTests {
    let pages = [String(repeating: "A", count: 2_000) + "THE QUOTE" + String(repeating: "B", count: 2_000), "NEXT PAGE TEXT", "LAST"]

    func input(history: [ChatTurn] = [], quote: String = "THE QUOTE", kind: RequestKind = .explain) -> ContextInput {
        let parts = ContextBuilder.surroundingParts(pageText: { pages.indices.contains($0) ? pages[$0] : nil }, pageIndex: 0, quote: quote)
        return ContextInput(title: "Report", headings: ["1. Intro", "2. Body"], nearestHeading: "1. Intro", pageNumber: 1,
                            before: parts.before, after: parts.after, quote: QuoteRef(selection: quote, pageIndex: 0), kind: kind, history: history,
                            language: .chinese)
    }

    @Test func surroundingIsPlusMinus1500() {
        let p = ContextBuilder.surroundingParts(pageText: { pages.indices.contains($0) ? pages[$0] : nil }, pageIndex: 0, quote: "THE QUOTE")
        #expect(p.before.count == 1_500)
        #expect(p.after.count == 1_500)
    }

    @Test func nearPageEdgeReachesIntoNeighbours() {
        let p = ContextBuilder.surroundingParts(pageText: { ["prev page end", "start QUOTE end", "next page start"][$0] },
                                                pageIndex: 1, quote: "QUOTE")
        #expect(p.before.contains("prev page end"))
        #expect(p.after.contains("next page start"))
    }

    @Test func fullRequestContainsContext() {
        let built = ContextBuilder(budget: 32_000).build(input())
        let user = built.request.turns.last!.text, system = built.request.system
        #expect(built.trimmed.isEmpty)
        #expect(system.contains("Document: Report") && system.contains("- 2. Body"))
        #expect(user.contains("Current section: 1. Intro") && user.contains("THE QUOTE"))
        #expect(user.hasSuffix("Explain the passage."))
        #expect(built.request.system.contains("Simplified Chinese"))
        #expect(built.request.turns.last?.role == .user)
    }

    @Test func translateUsesTargetLanguage() {
        var i = input(kind: .translate)
        let en = ContextBuilder(budget: 32_000).build(i).request.system
        #expect(en.contains("into Simplified Chinese"))
        i.quote = QuoteRef(selection: "磷酸铁锂电池", pageIndex: 0)
        #expect(ContextBuilder(budget: 32_000).build(i).request.system.contains("into English"))
        i.language = .english
        #expect(ContextBuilder(budget: 32_000).build(i).request.system.contains("into English"))
        i.quote = QuoteRef(selection: "Lithium iron phosphate", pageIndex: 0) // already in the app language
        #expect(ContextBuilder(budget: 32_000).build(i).request.system.contains("into Simplified Chinese"))
    }

    @Test func answerLanguageSetting() {
        var i = input()
        i.language = .english
        #expect(ContextBuilder(budget: 32_000).build(i).request.system.contains("Answer in English"))
    }

    @Test func historyKeepsLastSixAndAlternates() {
        let hist = (0..<10).map { ChatTurn(role: $0 % 2 == 0 ? .user : .assistant, text: "turn\($0)") }
        let turns = ContextBuilder(budget: 32_000).build(input(history: hist)).request.turns
        // last 6 of 10 = turn4...turn9, then the new user turn
        #expect(turns.count == 7)
        #expect(turns.first?.text == "turn4")
        for (a, b) in zip(turns, turns.dropFirst()) { #expect(a.role != b.role) }
    }

    @Test func trimOrder() {
        let hist = [ChatTurn(role: .user, text: String(repeating: "h", count: 3_000)), ChatTurn(role: .assistant, text: String(repeating: "i", count: 3_000))]
        let full = ContextBuilder(budget: .max).build(input(history: hist))
        // 1. Old turns go first.
        let t1 = ContextBuilder(budget: full.characterCount - 100).build(input(history: hist))
        #expect(t1.trimmed == [.oldTurns] && t1.request.turns.count == 1)
        // 2. Then headings.
        let noHist = ContextBuilder(budget: .max).build(input())
        let t2 = ContextBuilder(budget: noHist.characterCount - 5).build(input())
        #expect(t2.trimmed == [.headings] && !t2.request.system.contains("Outline"))
        // 3. Then surrounding text.
        let t3 = ContextBuilder(budget: noHist.characterCount - 1_000).build(input())
        #expect(t3.trimmed == [.headings, .surrounding])
        #expect(t3.request.turns[0].text.contains("THE QUOTE") && t3.characterCount <= noHist.characterCount - 1_000)
        // 4. Quote last; the question is never trimmed.
        let t4 = ContextBuilder(budget: 500).build(input(quote: String(repeating: "Q", count: 3_000), kind: .ask))
        #expect(t4.trimmed.last == .quote && t4.quoteWasCut)
        let q = ContextBuilder(budget: 10).build({ var i = input(kind: .ask); i.question = "What is LFP?"; return i }())
        #expect(q.request.turns.last!.text.hasSuffix("What is LFP?"))
    }

    @Test func translateSendsOnlyThePassage() {
        let hist = [ChatTurn(role: .user, text: "earlier"), ChatTurn(role: .assistant, text: "answer")]
        var i = input(history: hist, kind: .translate)
        i.isLocal = true
        i.memory = [MemoryNote(text: "a note", document: DocumentHandle(1), page: 1)]
        i.sessionDocuments = [SessionDocument(handle: DocumentHandle(1), name: "A.pdf"), SessionDocument(handle: DocumentHandle(2), name: "B.pdf")]
        i.prepared = PreparedDocument(pages: pages, overview: "Overview text.")
        let request = ContextBuilder(budget: 32_000).build(i).request
        #expect(request.turns == [ChatTurn(role: .user, text: "Passage:\n<<<\nTHE QUOTE\n>>>\n\nTranslate the passage.")])
        #expect(request.system == Prompts.system(kind: .translate, language: .chinese, translateTo: .chinese, rules: .full))
        #expect(request.documentBlock == nil)
    }

    @Test func onlineTranslateKeepsContextButNotTheDocument() {
        let hist = [ChatTurn(role: .user, text: "earlier"), ChatTurn(role: .assistant, text: "answer")]
        var i = input(history: hist, kind: .translate)
        i.prepared = PreparedDocument(pages: pages, overview: "Overview text.")
        let request = ContextBuilder(budget: 32_000).build(i).request
        #expect(request.turns.count > 1) // history kept
        #expect(request.documentBlock == nil)
        #expect(!request.system.contains("Overview text."))
    }

    @Test func stablePrefixAcrossQuestionsOnDifferentPages() {
        let pages = (0..<30).map { "Page \($0) text about batteries and cathodes. " + String(repeating: "filler words ", count: 80) }
        let doc = PreparedDocument(pages: pages, overview: "A battery report.\nKey terms: LFP.")
        let docs = [SessionDocument(handle: DocumentHandle(1), name: "A.pdf"), SessionDocument(handle: DocumentHandle(2), name: "B.pdf")]
        func ask(page: Int, section: String, question: String) -> ModelRequest {
            var i = ContextInput(title: "Report", headings: ["1. Intro", "2. Body"], nearestHeading: section, pageNumber: page + 1,
                                 before: "before \(page)", after: "after \(page)", quote: QuoteRef(selection: "Page \(page) text", pageIndex: page),
                                 kind: .ask, question: question, language: .english, rules: .short,
                                 currentDocument: docs[0], sessionDocuments: docs,
                                 memory: [MemoryNote(text: "note", document: DocumentHandle(1), page: 2)])
            i.prepared = doc
            return ContextBuilder(budget: ContextBuilder.localBudget).build(i).request
        }
        let a = ask(page: 3, section: "1. Intro", question: "What is LFP?")
        let b = ask(page: 17, section: "2. Body", question: "Why cathodes?")
        #expect(a.system == b.system)
        #expect(a.system.contains("Key terms: LFP.") && a.system.contains("D2 = B.pdf") && a.system.contains("- 2. Body"))
        for (r, page, question) in [(a, 4, "What is LFP?"), (b, 18, "Why cathodes?")] {
            let user = r.turns.last!.text
            #expect(!r.system.contains("Page: \(page)") && !r.system.contains("Current section"))
            #expect(user.hasSuffix(question))
            let order = ["Session notes", "Page: \(page)", "Current section", "Text around the passage", "Passage:", question]
                .map { user.range(of: $0)?.lowerBound }
            #expect(!order.contains(nil))
            #expect(order.compactMap { $0 } == order.compactMap { $0 }.sorted())
        }
    }

    @Test func localLimitsByKind() {
        func limits(_ kind: RequestKind, local: Bool, thinks: Bool = false, attempt: Int = 0) -> ModelRequest {
            var r = ModelRequest(system: "", turns: [], kind: kind, question: "", quote: nil)
            r.applyLimits(isLocal: local, thinks: thinks, attempt: attempt)
            return r
        }
        for kind in [RequestKind.translate, .explain] {
            let r = limits(kind, local: true)
            #expect(r.thinking == .off && r.maxTokens == ModelRequest.shortAnswerMaxTokens)
            #expect(r.answerDeadline == ModelRequest.localAnswerDeadline)
        }
        let ask = limits(.ask, local: true)
        #expect(ask.thinking == .auto && ask.maxTokens == 8_192 && ask.answerDeadline == ModelRequest.localAnswerDeadline)
        #expect(limits(.ask, local: true, attempt: 1).maxTokens == 16_384)
        #expect(limits(.ask, local: true, attempt: 3).maxTokens == 16_384)
        // Online: Translate never thinks; everything else as before, no deadline.
        let tr = limits(.translate, local: false)
        #expect(tr.thinking == .off && tr.maxTokens == 2_048 && tr.answerDeadline == nil)
        let ex = limits(.explain, local: false, thinks: true)
        #expect(ex.thinking == .auto && ex.maxTokens == 8_192 && ex.answerDeadline == nil)
        #expect(limits(.ask, local: false, thinks: true, attempt: 2).maxTokens == 32_768)
    }

    @Test func localShortRulesKeepPicturesAndMemoryForQuestionsOnly() {
        let explain = Prompts.system(kind: .explain, language: .english, translateTo: .chinese, rules: .short)
        let ask = Prompts.system(kind: .ask, language: .english, translateTo: .chinese, rules: .short)
        #expect(!explain.contains("```chart") && !explain.contains("<memory>") && explain.contains("[[p.12: exact words]]"))
        #expect(ask.contains("```chart") && ask.contains("<memory>"))
    }

    @Test func headingsCap() {
        let many = (0..<500).map { "Heading number \($0)" }
        let list = ContextBuilder.headingsList(many)
        #expect(list.reduce(0) { $0 + $1.count + 3 } <= ContextBuilder.headingsCap)
        #expect(list.first == "Heading number 0")
    }

    @Test func documentIndexOnGeneratedPDF() async throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for text in ["Alpha page text about batteries", "Beta page text about LFP"] {
            ctx.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)]))
            ctx.textPosition = CGPoint(x: 20, y: 150)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let index = DocumentTextIndex(data: data as Data)
        #expect(await index.pageCount == 2)
        #expect(await index.hasTextLayer())
        #expect(await index.pageContaining("LFP") == 1)
        #expect(await index.search("page text").count == 2)
        #expect(await index.pageText(0)?.contains("Alpha") == true)
    }
}

@Suite struct ContextMemoryTests {
    let docs = [SessionDocument(handle: DocumentHandle(1), name: "CPCA.pdf"), SessionDocument(handle: DocumentHandle(2), name: "CABIA.pdf")]

    func input(memory: [MemoryNote], quote: String = "THE QUOTE") -> ContextInput {
        ContextInput(title: "CPCA", before: String(repeating: "b", count: 800), after: String(repeating: "a", count: 800),
                     quote: QuoteRef(selection: quote, pageIndex: 0), kind: .explain, language: .english, rules: .short,
                     currentDocument: docs[0], sessionDocuments: docs, memory: memory)
    }

    @Test func documentsAndMemoryAreListed() {
        let mem = [MemoryNote(text: "Nov retail 1.32 M", document: DocumentHandle(1), page: 12),
                   MemoryNote(text: "Installs 76.5 GWh", document: DocumentHandle(2), page: 3)]
        let request = ContextBuilder(budget: 32_000).build(input(memory: mem)).request
        let user = request.turns.last!.text
        #expect(request.system.contains("D1 = CPCA.pdf (this tab)") && request.system.contains("D2 = CABIA.pdf"))
        #expect(user.contains("- [p.12] Nov retail 1.32 M"))
        #expect(user.contains("- [D2 p.3] Installs 76.5 GWh"))
    }

    @Test func singleDocumentSessionListsNoDocuments() {
        var i = input(memory: [])
        i.sessionDocuments = [docs[0]]
        let request = ContextBuilder(budget: 32_000).build(i).request
        #expect(!request.system.contains("Documents in this session") && !request.turns.last!.text.contains("Documents in this session"))
    }

    @Test func notesFromClosedTabsUseTheirFileName() {
        let mem = [MemoryNote(text: "old fact", document: DocumentHandle(7), documentName: "Gone.pdf", page: 2)]
        #expect(ContextBuilder(budget: 32_000).build(input(memory: mem)).request.turns.last!.text.contains("- [Gone.pdf p.2] old fact"))
    }

    @Test func currentDocumentNotesAreKeptFirstWhenTrimmed() {
        // Newest note is from D2, but the cap only fits two lines: the two D1 notes win.
        let mem = [MemoryNote(text: "d1 first", document: DocumentHandle(1)), MemoryNote(text: "d1 second", document: DocumentHandle(1)),
                   MemoryNote(text: "d2 newest " + String(repeating: "x", count: 150), document: DocumentHandle(2))]
        let lines = ContextBuilder.memoryLines(mem, current: docs[0], documents: docs, cap: 40)
        #expect(lines.map(\.line) == ["- d1 second", "- d1 first"])
    }

    @Test func memoryTrimsBeforeSurroundingAndNeverTouchesQuote() {
        let mem = (0..<10).map { MemoryNote(text: "note number \($0) " + String(repeating: "z", count: 100), document: DocumentHandle(1)) }
        let full = ContextBuilder(budget: .max).build(input(memory: mem))
        #expect(full.request.turns.last!.text.contains("note number 9"))
        let tight = ContextBuilder(budget: full.characterCount - 300).build(input(memory: mem))
        // The memory share is capped at a quarter of the budget, so fewer notes fit before any trimming.
        #expect(tight.request.turns.last!.text.components(separatedBy: "note number").count < 11)
        #expect(!tight.trimmed.contains(.surrounding))
        #expect(tight.request.turns.last!.text.contains("THE QUOTE") && tight.characterCount <= full.characterCount - 300)
        let tighter = ContextBuilder(budget: 1_900).build(input(memory: mem))
        #expect(tighter.trimmed.contains(.memory) && !tighter.request.turns.last!.text.contains("Session notes"))
        #expect(tighter.request.turns.last!.text.contains("THE QUOTE"))
    }

    @Test func shavingTakesFromTheLongerSide() {
        let (b, a) = ContextBuilder.shaved(before: "12", after: String(repeating: "a", count: 100), by: 50)
        #expect(b == "12" && a.count == 50)
        let (b2, a2) = ContextBuilder.shaved(before: String(repeating: "b", count: 100), after: String(repeating: "a", count: 100), by: 60)
        #expect(b2.count == 70 && a2.count == 70)
    }

    @Test func quoteLookupToleratesWhitespaceAndLigatures() {
        let page = "Intro text.\nThe ef\u{FB01}cient  battery\n pack costs 20% less. More text follows here."
        let p = ContextBuilder.surroundingParts(pageText: { _ in page }, pageIndex: 0, quote: "efficient battery pack costs 20% less", radius: 8)
        #expect(p.before.hasSuffix("The ") && p.before.count == 8)
        #expect(p.after.hasPrefix(". More"))
    }
}

@Suite struct MarkdownTests {
    @Test func blocks() {
        let md = "## Title\n\nSome **bold** text\nsecond line\n\n- one\n- two\n\n1. a\n2. b\n\n```\ncode\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |"
        let b = MarkdownBlocks.parse(md)
        #expect(b == [.heading(level: 2, text: "Title"), .paragraph("Some **bold** text\nsecond line"),
                      .list(ordered: false, items: ["one", "two"]), .list(ordered: true, items: ["a", "b"]),
                      .code("code"), .table(rows: [["A", "B"], ["1", "2"]])])
    }

    @Test func unterminatedCodeWhileStreaming() {
        #expect(MarkdownBlocks.parse("```\nlet x") == [.code("let x")])
    }
}

@Suite struct AppLanguageFollowsMacTests {
    @Test func resolvesFromBundleThenPreferred() {
        #expect(AppLanguage.resolve(bundleLocalizations: ["zh-Hans"], preferredLanguages: ["en-US"]) == .chinese)
        #expect(AppLanguage.resolve(bundleLocalizations: ["en"], preferredLanguages: ["zh-Hans-CN"]) == .english)
        #expect(AppLanguage.resolve(bundleLocalizations: [], preferredLanguages: ["zh-Hant-TW"]) == .chinese)
        #expect(AppLanguage.resolve(bundleLocalizations: [], preferredLanguages: ["fr-FR"]) == .english)
    }
}

@Suite struct AnswerQuoteContextTests {
    let answer = "Lithium iron phosphate is cheaper. Nickel-rich cells store more energy per kilogram."

    func input(fromAnswer: Bool, answerContext: String?) -> ContextInput {
        var i = ContextInput(title: "Report", headings: ["1. Intro"], nearestHeading: "1. Intro", pageNumber: 4,
                             before: "PDF BEFORE", after: "PDF AFTER",
                             quote: fromAnswer ? QuoteRef(selection: "cheaper", answer: UUID())
                                               : QuoteRef(selection: "cheaper", pageIndex: 3),
                             kind: .explain, language: .english)
        i.answerContext = answerContext
        return i
    }

    @Test func answerQuoteBringsWholeAnswerInsteadOfPdfText() {
        let user = ContextBuilder(budget: 32_000).build(input(fromAnswer: true, answerContext: answer)).request.turns.last!.text
        #expect(user.contains("selected in this earlier answer"))
        #expect(user.contains(answer))
        #expect(user.contains("Passage:\n<<<\ncheaper\n>>>"))
        #expect(!user.contains("PDF BEFORE") && !user.contains("PDF AFTER") && !user.contains("Page: 4"))
    }

    @Test func pageQuoteIgnoresAnswerContext() {
        let user = ContextBuilder(budget: 32_000).build(input(fromAnswer: false, answerContext: answer)).request.turns.last!.text
        #expect(!user.contains("earlier answer") && user.contains("PDF BEFORE") && user.contains("Page: 4"))
    }

    @Test func longAnswerIsShavedBeforeTheQuote() {
        var i = input(fromAnswer: true, answerContext: String(repeating: "word ", count: 5_000))
        i.quote = QuoteRef(selection: "cheaper", answer: UUID())
        let built = ContextBuilder(budget: 4_000).build(i)
        #expect(built.trimmed.contains(.answer) && !built.trimmed.contains(.quote))
        #expect(built.request.turns.last!.text.contains("Passage:\n<<<\ncheaper\n>>>"))
        #expect(built.characterCount <= 4_000)
    }

    @Test func quoteSourceIsRecorded() {
        let id = UUID()
        #expect(QuoteRef(selection: "x", answer: id).source == .answer(id))
        #expect(QuoteRef(selection: "x", pageIndex: 2).source == .page)
    }
}

@Suite struct AreaQuoteTests {
    let box = CGRect(x: 90, y: 280, width: 200, height: 90)

    @Test func captionIsTheClosestFigureLine() {
        let lines = [
            CaptionLine(text: "Body text above.", bounds: CGRect(x: 90, y: 380, width: 300, height: 12)),
            CaptionLine(text: "Figure 3: NEV retail by month", bounds: CGRect(x: 90, y: 255, width: 250, height: 12)),
            CaptionLine(text: "Table 2: far away", bounds: CGRect(x: 90, y: 100, width: 250, height: 12)),
            CaptionLine(text: "图 4 附近的另一行", bounds: CGRect(x: 90, y: 390, width: 250, height: 12)),
        ]
        #expect(AreaCaption.nearest(lines: lines, box: box) == "Figure 3: NEV retail by month")
        #expect(AreaCaption.nearest(lines: [lines[0], lines[2]], box: box) == nil)
        #expect(AreaCaption.nearest(lines: [CaptionLine(text: "表示这是正文", bounds: box)], box: box) == nil)
    }

    @Test func promptCarriesAreaLineCaptionAndInnerText() {
        let quote = QuoteRef(area: box, pageIndex: 2, thumbnail: Data(), innerText: "LFP 81%")
        #expect(quote.isArea && quote.text == "LFP 81%")
        var input = ContextInput(pageNumber: 3, quote: quote, kind: .explain, language: .english)
        input.areaCaption = "Figure 3: Chemistry share"
        input.images = [ImageAttachment(png: Data([1]), description: "page", pixelWidth: 10, pixelHeight: 10)]
        let built = ContextBuilder(budget: 10_000).build(input)
        let user = built.request.turns.last!.text
        #expect(user.contains("drew a box around an area on page 3"))
        #expect(user.contains("red rectangle"))
        #expect(user.contains("Figure 3: Chemistry share"))
        #expect(user.contains("Passage:\n<<<\nLFP 81%\n>>>"))
        #expect(built.request.images.count == 1)

        // No picture and no text: the line says so, and there is no Passage block.
        let bare = ContextInput(pageNumber: 3, quote: QuoteRef(area: box, pageIndex: 2, thumbnail: Data(), innerText: ""), kind: .ask,
                                question: "What is this?", language: .english)
        let text = ContextBuilder(budget: 10_000).build(bare).request.turns.last!.text
        #expect(text.contains("no selectable text"))
        #expect(!text.contains("red rectangle") && !text.contains("Passage:"))
    }
}
