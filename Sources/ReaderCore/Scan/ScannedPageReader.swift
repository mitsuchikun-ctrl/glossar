import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

// Reading scanned pages. Words are recognised on the Mac with Apple's Vision framework (offline, off the
// main thread, one page at a time). Each recognised page comes back as a one-page PDF = the original picture plus an
// invisible text layer (what OCR tools such as OCRmyPDF do), so PDFKit selection, copy and search work on it as on any
// text PDF. The window swaps the finished page in for the scanned one.

/// One recognised line: its words and where they sit on the page (0...1, origin bottom-left, as Vision reports it).
public struct RecognizedLine: Sendable, Equatable, Codable {
    public var text: String
    public var box: CGRect

    public init(text: String, box: CGRect) {
        self.text = text
        self.box = box
    }
}

/// A scanned page after recognition.
public struct ScannedPage: Sendable {
    /// 0-based page in the document.
    public var index: Int
    /// A one-page PDF: the scan with an invisible text layer. Nil when nothing was recognised.
    public var pdfData: Data?
    /// What was recognised, in reading order (empty when the page has no words).
    public var text: String
    /// What was recognised, line by line (kept so bilingual reading can build paragraphs and the cache can store it).
    public var lines: [RecognizedLine] = []
}

/// The pure decisions around scanned pages (unit-tested).
public enum ScanText {
    /// A document counts as scanned when at least half of its pages have no text; only those pages are read.
    /// (A text PDF with one blank page is left alone.)
    public static func pagesToRead(hasText: [Bool]) -> [Int] {
        let missing = hasText.indices.filter { !hasText[$0] }
        guard !missing.isEmpty, missing.count * 2 >= hasText.count else { return [] }
        return missing
    }

    /// Reading order for the work: the page being read first, then the nearest ones, so what is on screen is ready first.
    public static func order(_ pages: [Int], startingAt current: Int) -> [Int] {
        pages.sorted { a, b in
            let da = abs(a - current), db = abs(b - current)
            return da != db ? da < db : a < b
        }
    }

    /// The page's words as plain text: lines top to bottom (a line that is higher by less than half a line height counts
    /// as the same row and reads left to right), one line per row break, blank pieces dropped.
    public static func assemble(_ lines: [RecognizedLine]) -> String {
        inReadingOrder(lines).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
    }

    /// Lines top to bottom (same row: left to right), blank pieces dropped.
    static func inReadingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted { a, b in
            let sameRow = abs(a.box.midY - b.box.midY) < min(a.box.height, b.box.height) / 2
            return sameRow ? a.box.minX < b.box.minX : a.box.midY > b.box.midY
        }
    }

    /// The recognised lines as page lines for the paragraph reader: boxes scaled to the page (`pageSize` in points,
    /// as displayed), reading order. They have no range in the page's string (their text is not read from PDFKit).
    public static func textLines(_ lines: [RecognizedLine], pageSize: CGSize, origin: CGPoint = .zero) -> [TextLine] {
        inReadingOrder(lines).map {
            TextLine(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), range: NSRange(location: 0, length: 0),
                     bounds: CGRect(x: origin.x + $0.box.minX * pageSize.width, y: origin.y + $0.box.minY * pageSize.height,
                                    width: $0.box.width * pageSize.width, height: $0.box.height * pageSize.height))
        }
    }
}

/// Reads scanned pages. Everything here is synchronous and thread-safe: call it from a background task.
public enum ScannedPageReader {
    /// Languages asked for, filtered to what this Mac's Vision supports.
    static let languages = ["zh-Hans", "zh-Hant", "en-US"]

    /// Reads the pages of `data` one by one and hands each finished page to `onPage`; stops quietly when cancelled.
    /// Works on its own copy of the document (PDFKit isn't thread-safe).
    /// Pages in `known` (read on an earlier visit, from the cache) are not recognised again: their lines are used as they are.
    public static func read(data: Data, password: String?, pages: [Int], known: [Int: [RecognizedLine]] = [:],
                            onPage: (ScannedPage) -> Void) {
        guard let document = PDFDocument(data: data) else { return }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else { return }
        }
        for index in pages {
            if Task.isCancelled { return }
            guard let page = document.page(at: index), let ref = page.pageRef else { continue }
            let result = autoreleasepool { read(page: ref, index: index, known: known[index]) }
            onPage(result)
        }
    }

    static func read(page: CGPDFPage, index: Int, known: [RecognizedLine]? = nil) -> ScannedPage {
        let lines: [RecognizedLine]
        if let known {
            lines = known
        } else if let image = render(page: page) {
            lines = recognize(image)
        } else {
            lines = []
        }
        guard !lines.isEmpty else { return ScannedPage(index: index, pdfData: nil, text: "") }
        return ScannedPage(index: index, pdfData: textLayerPDF(page: page, lines: lines), text: ScanText.assemble(lines), lines: lines)
    }

    // MARK: Recognition

    /// Words in a picture, line by line (accurate mode, on-device).
    public static func recognize(_ image: CGImage) -> [RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let supported = try? request.supportedRecognitionLanguages() {
            let wanted = languages.filter { supported.contains($0) }
            if !wanted.isEmpty { request.recognitionLanguages = wanted }
        }
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            return RecognizedLine(text: top.string, box: observation.boundingBox)
        }
    }

    // MARK: Drawing

    /// The page as the reader sees it (cropped, rotated), at about 300 dpi but at most ~3000 px on the long side.
    private static func render(page: CGPDFPage) -> CGImage? {
        let size = displaySize(page)
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = max(1, min(4, 3000 / max(size.width, size.height)))
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// Size of the page as displayed: the crop box, turned when the page is rotated a quarter.
    private static func displaySize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// A one-page PDF: the original page, then every line as invisible text sitting exactly over its picture,
    /// stretched to the line's width so a drag-selection follows the printed line.
    static func textLayerPDF(page: CGPDFPage, lines: [RecognizedLine]) -> Data? {
        let size = displaySize(page)
        var media = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: media, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines {
            let box = CGRect(x: line.box.minX * size.width, y: line.box.minY * size.height,
                             width: line.box.width * size.width, height: line.box.height * size.height)
            guard box.width > 0, box.height > 0 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, max(4, box.height * 0.85), nil)
            let attributed = NSAttributedString(string: line.text, attributes: [.font: font])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let natural = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard natural > 0 else { continue }
            ctx.textMatrix = CGAffineTransform(a: box.width / natural, b: 0, c: 0, d: 1, tx: box.minX, ty: box.minY + box.height * 0.2)
            CTLineDraw(ctLine, ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}
