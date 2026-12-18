import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// Paragraphs of a page for bilingual reading mode.

/// One line of page text with its place on the page.
public struct TextLine: Sendable, Equatable {
    public var text: String
    /// UTF-16 range in `PDFPage.string`.
    public var range: NSRange
    /// PDF page space (points, origin bottom-left).
    public var bounds: CGRect

    public init(text: String, range: NSRange, bounds: CGRect) {
        self.text = text
        self.range = range
        self.bounds = bounds
    }
}

/// Merges text lines into paragraphs, keeps headings, and turns table-like runs into figures. Pure: no PDFKit.
public enum ParagraphMerger {
    static let terminals: Set<Character> = [".", "。", "!", "！", "?", "？", ":", "：", ";", "；", "\u{201D}", "\"", ")", "）"]

    public static func merge(lines rawLines: [TextLine], pageIndex: Int) -> [PageParagraph] {
        let lines = rawLines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return [] }
        let bodyHeight = median(lines.filter { $0.text.count >= 20 }.map(\.bounds.height))
            ?? median(lines.map(\.bounds.height)) ?? 12
        let bodyWidth = lines.filter { $0.text.count >= 40 }.map(\.bounds.width).max()
            ?? lines.map(\.bounds.width).max() ?? 0
        let lineGap = typicalLineGap(lines, bodyHeight: bodyHeight)

        var blocks: [Block] = []
        var i = 0
        while i < lines.count {
            // A run of short, number-heavy lines is a table: show it as a picture.
            let run = tableRun(lines, from: i)
            if run > 0 {
                blocks.append(Block(lines: Array(lines[i..<(i + run)]), isFigure: true))
                i += run
                continue
            }
            var group = [lines[i]]
            var j = i + 1
            while j < lines.count, tableRun(lines, from: j) == 0,
                  !startsNew(prev: group[group.count - 1], cur: lines[j], bodyHeight: bodyHeight, bodyWidth: bodyWidth,
                             lineGap: lineGap) {
                group.append(lines[j])
                j += 1
            }
            blocks.append(Block(lines: group, isFigure: false))
            i = j
        }

        return blocks.enumerated().map { n, block in
            let bounds = block.lines.dropFirst().reduce(block.lines[0].bounds) { $0.union($1.bounds) }
            let range = block.lines.dropFirst().reduce(block.lines[0].range) { NSUnionRange($0, $1.range) }
            let id = "p\(pageIndex)-\(n)"
            if block.isFigure {
                return PageParagraph(id: id, pageIndex: pageIndex, kind: .figure, text: "", bounds: bounds, range: nil)
            }
            let text = join(block.lines.map(\.text))
            let kind: PageParagraph.Kind = isHeading(block.lines, text: text, bodyHeight: bodyHeight) ? .heading : .text
            return PageParagraph(id: id, pageIndex: pageIndex, kind: kind, text: text, bounds: bounds, range: range)
        }
    }

    private struct Block {
        var lines: [TextLine]
        var isFigure: Bool
    }

    // MARK: Splitting

    /// The usual space between two lines of one paragraph on this page: the lower quartile of small gaps, so a
    /// few paragraph gaps on a short page don't count as leading.
    static func typicalLineGap(_ lines: [TextLine], bodyHeight h: CGFloat) -> CGFloat {
        let gaps = zip(lines, lines.dropFirst()).map { $0.bounds.minY - $1.bounds.maxY }.filter { $0 >= 0 && $0 < h }.sorted()
        return gaps.isEmpty ? 0 : gaps[gaps.count / 4]
    }

    static func startsNew(prev: TextLine, cur: TextLine, bodyHeight h: CGFloat, bodyWidth: CGFloat,
                          lineGap: CGFloat = 0) -> Bool {
        let p = prev.bounds, c = cur.bounds
        if c.midY > p.midY + 0.5 * h { return true } // jumped up: next column or block
        if p.minY - c.maxY > max(0.45 * h, lineGap + 0.35 * h) { return true } // a blank gap, wider than usual leading
        let ratio = c.height / max(p.height, 0.1)
        if ratio > 1.25 || ratio < 0.8 { return true } // size change: heading or caption
        let ended = endsSentence(prev.text)
        if startsWithMarker(cur.text) { return true }
        if ended, bodyWidth > 0, p.width < 0.72 * bodyWidth { return true } // short last line
        if ended, c.minX - p.minX > 1.2 * h { return true } // first-line indent
        return false
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return terminals.contains(last)
    }

    /// "•", "-", "1.", "(a)", "一、" at the start of a line.
    static func startsWithMarker(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let first = t.first else { return false }
        if "•·▪◦‣-–—*".contains(first) { return t.count > 1 && t.dropFirst().first?.isWhitespace == true }
        return t.range(of: #"^(\d{1,2}[.)]|\(\w{1,2}\)|[一二三四五六七八九十]+、)\s*\S"#, options: .regularExpression) != nil
    }

    /// Length of a table-like run starting at `i` (0 if none): at least 5 short lines, most containing a digit.
    static func tableRun(_ lines: [TextLine], from i: Int) -> Int {
        var n = 0
        while i + n < lines.count, lines[i + n].text.trimmingCharacters(in: .whitespaces).count <= 18 { n += 1 }
        guard n >= 5 else { return 0 }
        let withDigit = lines[i..<(i + n)].filter { $0.text.contains(where: \.isNumber) }.count
        return Double(withDigit) / Double(n) >= 0.6 ? n : 0
    }

    // MARK: Headings and joining

    static func isHeading(_ lines: [TextLine], text: String, bodyHeight: CGFloat) -> Bool {
        guard lines.count <= 2, text.count <= 100 else { return false }
        if let last = text.last, ".。,，;；".contains(last) { return false }
        let height = median(lines.map(\.bounds.height)) ?? bodyHeight
        if height >= 1.15 * bodyHeight { return true }
        if text.range(of: #"^(\d+(\.\d+)*[.)]?\s|第[一二三四五六七八九十百\d]+[章节篇部]|Chapter\s+\d+|[IVX]+\.\s)"#, options: .regularExpression) != nil,
           text.count <= 80 { return true }
        let letters = text.filter(\.isLetter)
        return letters.count >= 4 && letters == letters.uppercased() && letters.contains { $0.isASCII }
    }

    /// Lines to one string: a hyphen at a line end is dropped before a lowercase continuation; Chinese needs no
    /// space between lines.
    static func join(_ parts: [String]) -> String {
        var out = ""
        for raw in parts {
            let part = raw.trimmingCharacters(in: .whitespaces)
            guard !part.isEmpty else { continue }
            if out.isEmpty { out = part; continue }
            if out.hasSuffix("-"), let f = part.first, f.isLowercase, let before = out.dropLast().last, before.isLetter {
                out.removeLast()
                out += part
            } else if let l = out.unicodeScalars.last, let f = part.unicodeScalars.first, Language.isCJK(l) || Language.isCJK(f) {
                out += part
            } else {
                out += " " + part
            }
        }
        return tidyCJKSpacing(out)
    }

    /// PDF text often puts a space after full-width punctuation or between Han characters ("年， 中国");
    /// drop those spaces. Spaces between Han and Latin text or digits are kept.
    static func tidyCJKSpacing(_ text: String) -> String {
        func tight(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { s in
                Language.isCJK(s) || (0x3000...0x303F).contains(s.value) || (0xFF00...0xFFEF).contains(s.value)
            }
        }
        func punct(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { (0x3001...0x303F).contains($0.value) || (0xFF01...0xFF60).contains($0.value) }
        }
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " {
                var j = i
                while j < chars.count, chars[j] == " " { j += 1 }
                let before = out.last, after = j < chars.count ? chars[j] : nil
                if let b = before, let a = after, (punct(b) || punct(a) || (tight(b) && tight(a))) {
                    i = j
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    static func median(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s[s.count / 2]
    }
}

/// Paragraph extraction and region rendering on this actor's own `PDFDocument` copy (PDFKit isn't thread-safe, C7).
public actor ParagraphIndex {
    private let document: PDFDocument?
    private var cache: [Int: [PageParagraph]] = [:]
    /// Words read from scanned pages: the paragraphs of such a page are built from these, not from the (empty) text layer.
    private var recognized: [Int: [RecognizedLine]] = [:]

    public init(data: Data) {
        self.document = PDFDocument(data: data)
    }

    public var pageCount: Int { document?.pageCount ?? 0 }

    /// A scanned page was read: its paragraphs are built from these lines from now on.
    public func setRecognized(_ lines: [RecognizedLine], page index: Int) {
        recognized[index] = lines
        cache[index] = nil
    }

    /// The blocks of a page in reading order. A page with (almost) no text is one figure: the whole page.
    public func paragraphs(page index: Int) -> [PageParagraph] {
        if let hit = cache[index] { return hit }
        guard let document, !document.isLocked, index >= 0, index < document.pageCount, let page = document.page(at: index) else { return [] }
        if let lines = recognized[index], ScanText.assemble(lines).count >= 30 {
            let box = page.bounds(for: .cropBox)
            let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
            let found = ParagraphMerger.merge(lines: ScanText.textLines(lines, pageSize: size, origin: page.rotation % 180 == 0 ? box.origin : .zero), pageIndex: index).map { p in
                var p = p
                p.range = nil // recognised words have no place in the page's string: a click reveals the page
                return p
            }
            cache[index] = found
            return found
        }
        let string = (page.string ?? "") as NSString
        var result: [PageParagraph]
        if string.trimmingCharacters(in: .whitespacesAndNewlines).count < 30 {
            let bounds = page.bounds(for: .cropBox)
            result = [PageParagraph(id: "p\(index)-0", pageIndex: index, kind: .figure, text: "", bounds: bounds, range: nil)]
        } else {
            result = ParagraphMerger.merge(lines: Self.lines(of: page, string: string), pageIndex: index)
        }
        cache[index] = result
        return result
    }

    static func lines(of page: PDFPage, string: NSString) -> [TextLine] {
        var lines: [TextLine] = []
        var last = CGRect(x: 0, y: 0, width: 0, height: 0)
        var start = 0
        let length = string.length
        func emit(_ range: NSRange) {
            let text = string.substring(with: range).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            if let bounds = page.selection(for: range)?.bounds(for: page), !bounds.isEmpty { last = bounds }
            lines.append(TextLine(text: text, range: range, bounds: last))
        }
        var i = 0
        while i < length {
            let c = string.character(at: i)
            if c == 0x0A || c == 0x0D {
                emit(NSRange(location: start, length: i - start))
                if c == 0x0D, i + 1 < length, string.character(at: i + 1) == 0x0A { i += 1 }
                start = i + 1
            }
            i += 1
        }
        if start < length { emit(NSRange(location: start, length: length - start)) }
        return lines
    }

    /// PNG of an area of a page (a table, chart or picture), `maxWidth` pixels wide at most.
    public func renderRegion(page index: Int, rect: CGRect, maxWidth: CGFloat = 1_400) -> Data? {
        guard let document, !document.isLocked, let page = document.page(at: index) else { return nil }
        let area = rect.insetBy(dx: -4, dy: -4).intersection(page.bounds(for: .cropBox))
        guard !area.isNull, area.width > 1, area.height > 1 else { return nil }
        let scale = min(maxWidth / area.width, 3)
        let size = CGSize(width: ceil(area.width * scale), height: ceil(min(area.height * scale, 4_000)))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.scaleBy(x: size.width / area.width, y: size.height / area.height)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        page.draw(with: .cropBox, to: ctx)
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
