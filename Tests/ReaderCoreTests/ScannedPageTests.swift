import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import ReaderCore

@Suite("Scanned pages")
struct ScannedPageTests {
    @Test("A mostly scanned document reads only its empty pages; one blank page in a text PDF is left alone")
    func pagesToRead() {
        #expect(ScanText.pagesToRead(hasText: [false, false, true]) == [0, 1])
        #expect(ScanText.pagesToRead(hasText: [true, true, true, false]).isEmpty)
        #expect(ScanText.pagesToRead(hasText: [true, true]).isEmpty)
        #expect(ScanText.pagesToRead(hasText: [false, true]) == [0])
    }

    @Test("The page on screen is read first, then its neighbours")
    func order() {
        #expect(ScanText.order([0, 1, 2, 3, 4], startingAt: 3) == [3, 2, 4, 1, 0])
    }

    @Test("Lines read top to bottom; pieces on one row read left to right; blanks are dropped")
    func assemble() {
        let lines = [
            RecognizedLine(text: "second", box: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05)),
            RecognizedLine(text: "  ", box: CGRect(x: 0.1, y: 0.3, width: 0.3, height: 0.05)),
            RecognizedLine(text: "right", box: CGRect(x: 0.6, y: 0.9, width: 0.2, height: 0.05)),
            RecognizedLine(text: "left", box: CGRect(x: 0.1, y: 0.902, width: 0.2, height: 0.05)),
        ]
        #expect(ScanText.assemble(lines) == "left\nright\nsecond")
    }

    /// A white page picture with black words, as a scanner would make it.
    private func scanPDF(_ words: String) -> Data? {
        let size = CGSize(width: 612, height: 792)
        var box = CGRect(origin: .zero, size: size)
        let w = 1224, h = 1584
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
        let font = CTFontCreateWithName("Helvetica" as CFString, 90, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.font: font,
                   .foregroundColor: CGColor(gray: 0, alpha: 1)]))
        bitmap.textPosition = CGPoint(x: 80, y: 1100)
        CTLineDraw(line, bitmap)
        guard let image = bitmap.makeImage() else { return nil }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: box)
        pdf.endPDFPage()
        pdf.closePDF()
        return data as Data
    }

    @Test("A scanned page is read and comes back as a page whose text can be selected")
    func readsScan() throws {
        let data = try #require(scanPDF("Hello Glossar reader"))
        #expect(PDFDocument(data: data)?.page(at: 0)?.string?.isEmpty != false) // really no text layer
        var pages: [ScannedPage] = []
        ScannedPageReader.read(data: data, password: nil, pages: [0]) { pages.append($0) }
        let page = try #require(pages.first)
        #expect(page.text.localizedCaseInsensitiveContains("glossar"))
        let newData = try #require(page.pdfData)
        let shown = try #require(PDFDocument(data: newData)?.page(at: 0))
        #expect((shown.string ?? "").localizedCaseInsensitiveContains("glossar"))
        let range = (shown.string! as NSString).range(of: "Glossar", options: .caseInsensitive)
        #expect(shown.selection(for: range)?.bounds(for: shown).isEmpty == false)
    }

    @Test("Recognised words replace the empty text of a page in the index")
    func indexUsesRecognizedText() async throws {
        let data = try #require(scanPDF("Anything"))
        let index = DocumentTextIndex(data: data)
        #expect(await index.hasTextLayer() == false)
        await index.setRecognizedText("Hello Glossar reader", forPage: 0)
        #expect(await index.pageText(0) == "Hello Glossar reader")
        #expect(await index.hasTextLayer())
        #expect(await index.search("glossar").count == 1)
    }

    private func sampleLines() -> [RecognizedLine] {
        (0..<4).map { n in
            RecognizedLine(text: "This is line number \(n) of a scanned paragraph that goes on",
                           box: CGRect(x: 0.1, y: 0.9 - Double(n) * 0.03, width: 0.8, height: 0.02))
        }
    }

    @Test("Bilingual builds paragraphs for a scanned page from its recognised lines (no range: a click reveals the page)")
    func bilingualUsesRecognizedLines() async throws {
        let data = try #require(scanPDF("Anything"))
        let index = ParagraphIndex(data: data)
        let before = await index.paragraphs(page: 0)
        #expect(before.count == 1 && before[0].kind == .figure) // today's behaviour: the whole page as a picture
        await index.setRecognized(sampleLines(), page: 0)
        let found = await index.paragraphs(page: 0)
        #expect(found.count == 1)
        #expect(found[0].kind == .text)
        #expect(found[0].text.contains("line number 0") && found[0].text.contains("line number 3"))
        #expect(found[0].range == nil)
        #expect(found[0].bounds.width > 400) // scaled to the 612 pt page
    }

    @Test("Recognised lines are kept per document and merged on save; a missing or damaged file reads as empty")
    func cacheRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scan-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ScanCache.load(key: "abc123", in: dir).isEmpty)
        ScanCache.save([0: sampleLines()], key: "abc123", in: dir)
        ScanCache.save([2: []], key: "abc123", in: dir)
        let loaded = ScanCache.load(key: "abc123", in: dir)
        #expect(loaded[0] == sampleLines())
        #expect(loaded[2]?.isEmpty == true)
        #expect(ScanCache.load(key: "def456", in: dir).isEmpty)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("abc123.json"))
        #expect(ScanCache.load(key: "abc123", in: dir).isEmpty)
    }

    @Test("A page with cached lines comes back without being recognised again")
    func knownLinesSkipRecognition() throws {
        let data = try #require(scanPDF("Hello"))
        let known = [RecognizedLine(text: "Cached words only", box: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.05))]
        var pages: [ScannedPage] = []
        ScannedPageReader.read(data: data, password: nil, pages: [0], known: [0: known]) { pages.append($0) }
        let page = try #require(pages.first)
        #expect(page.text == "Cached words only") // the picture says "Hello"; Vision did not run
        #expect(page.lines == known)
        #expect(page.pdfData != nil)
    }
}
