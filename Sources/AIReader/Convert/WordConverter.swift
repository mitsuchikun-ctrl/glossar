import AppKit
import Foundation
import ReaderCore

// OWNER: Stage 5 Worker A.

enum WordConverter {
    /// A .docx laid out as pages (A4 or Letter by the Mac's region), headings as the PDF outline.
    @MainActor
    static func pdfData(from data: Data) async throws -> Data {
        let page = WordPageLayout.forCurrentRegion()
        let result = await Task.detached(priority: .userInitiated) { WordRenderer.render(data, page: page) }.value
        switch result {
        case .success(let pdf): return pdf
        case .failure(.unreadable): throw ConversionError.unreadable
        case .failure(.empty): throw ConversionError.empty
        }
    }
}

nonisolated enum WordFailure: Error { case unreadable, empty }

/// Paper and margins: US Letter with 0.75 in margins in the US/Canada, else A4 with 2 cm margins.
nonisolated struct WordPageLayout: Sendable {
    var size: CGSize
    var margin: CGFloat

    static func forCurrentRegion(_ locale: Locale = .current) -> WordPageLayout {
        let region = locale.region?.identifier ?? ""
        if ["US", "CA"].contains(region) || locale.measurementSystem == .us {
            return WordPageLayout(size: CGSize(width: 612, height: 792), margin: 54)
        }
        return WordPageLayout(size: CGSize(width: 595.28, height: 841.89), margin: 56.69)
    }
}

/// .docx → paginated PDF with real text, off the main actor. AppKit's importer reads the text, lists, tables and
/// direct formatting; `WordPackageInfo` adds what it ignores (heading styles, pictures). TextKit 1 then lays the
/// text out page by page (a form feed from a Word page break starts a new page) and draws it into a PDF context.
/// Every AppKit/TextKit object here is created and used on this one thread only.
nonisolated enum WordRenderer {
    static let headingKey = NSAttributedString.Key("AIReaderHeadingLevel")

    static func render(_ data: Data, page: WordPageLayout) -> Result<Data, WordFailure> {
        guard let zip = WordZip(data: data),
              let imported = try? NSAttributedString(
                data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                documentAttributes: nil)
        else { return .failure(.unreadable) }
        let text = NSMutableAttributedString(attributedString: imported)
        let package = WordPackageInfo(zip: zip)
        let bodyWidth = page.size.width - 2 * page.margin, bodyHeight = page.size.height - 2 * page.margin
        if !package.namesTimes { useSystemFontForUnsetRuns(text) }
        enrich(text, package: package, zip: zip, maxImage: CGSize(width: bodyWidth, height: bodyHeight * 0.9))
        forcePrintColors(text)
        styleTables(text)
        fitAttachments(text, max: CGSize(width: bodyWidth, height: bodyHeight * 0.9))

        let hasContent = text.string.contains { !$0.isWhitespace && $0 != "\u{FFFC}" }
            || text.containsAttachments(in: NSRange(location: 0, length: text.length))
        guard hasContent else { return .failure(.empty) }

        // Layout: one text container per page until every glyph is placed.
        let storage = NSTextStorage(attributedString: text)
        let layout = WordLayoutManager()
        layout.allowsNonContiguousLayout = false
        layout.backgroundLayoutEnabled = false
        storage.addLayoutManager(layout)
        let glyphCount = layout.numberOfGlyphs
        var pages: [WordPage] = []
        var placed = 0
        while placed < glyphCount {
            let container = NSTextContainer(size: CGSize(width: bodyWidth, height: bodyHeight))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            var range = layout.glyphRange(for: container)
            var scale: CGFloat = 1
            if range.length == 0 {
                // A line taller than a page (a huge table row, a giant font, an inline picture the importer sized):
                // give it a page of its own, as tall as the line, drawn scaled down to fit. Never drop it.
                container.size = CGSize(width: bodyWidth, height: bodyHeight * 50)
                let line = layout.lineFragmentRect(forGlyphAt: placed, effectiveRange: nil)
                container.size = CGSize(width: bodyWidth, height: max(bodyHeight, ceil(line.maxY) + 1))
                range = layout.glyphRange(for: container)
                guard range.length > 0 else { break }  // nothing TextKit can place at any size: stop, don't loop
            }
            // TextKit also places a lone line or glyph that overflows the page (a 150 pt letter, a wide unbreakable
            // run) without stalling: shrink that page so nothing is clipped off its edges.
            let used = layout.usedRect(for: container)
            if used.maxX > bodyWidth + 0.5 || used.maxY > bodyHeight + 0.5 {
                scale = min(1, bodyWidth / max(used.maxX, 1), bodyHeight / max(used.maxY, 1))
            }
            pages.append(WordPage(container: container, glyphs: range, scale: scale))
            placed = max(placed, NSMaxRange(range))
        }
        guard !pages.isEmpty else { return .failure(.empty) }

        layout.indexWideGlyphs()
        let outline = outline(storage: storage, layout: layout, pages: pages, page: page)
        guard let pdf = draw(pages, layout: layout, page: page, outline: outline) else { return .failure(.unreadable) }
        return .success(PDFToUnicodeRepair.repaired(pdf)) // safety net: lookalike CJK radicals → real characters
    }

    /// One printed page: its text container, the glyphs on it and the scale it is drawn at (below 1 only for a
    /// single line taller than a page).
    struct WordPage {
        let container: NSTextContainer
        let glyphs: NSRange
        let scale: CGFloat
    }

    /// Attachments larger than the page body (pictures the importer placed at their full size) are shrunk to fit,
    /// keeping their aspect ratio, so no picture is taller or wider than a page.
    private static func fitAttachments(_ text: NSMutableAttributedString, max limit: CGSize) {
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            var size = attachment.bounds.size
            if size.width <= 0 || size.height <= 0 {
                size = attachment.image?.size ?? attachment.attachmentCell?.cellSize() ?? .zero
            }
            guard size.width > 0, size.height > 0 else { return }
            let scale = min(1, limit.width / size.width, limit.height / size.height)
            guard scale < 1 else { return }
            attachment.bounds = CGRect(origin: attachment.bounds.origin,
                                       size: CGSize(width: size.width * scale, height: size.height * scale))
        }
    }

    /// Draws the pages into PDF data. The context is released before returning, so the data is complete.
    private static func draw(_ pages: [WordPage], layout: NSLayoutManager,
                             page: WordPageLayout, outline: NSDictionary?) -> Data? {
        let pdf = NSMutableData()
        var box = CGRect(origin: .zero, size: page.size)
        guard let consumer = CGDataConsumer(data: pdf as CFMutableData),
              let cg = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        let origin = CGPoint(x: page.margin, y: page.margin)
        let previous = NSGraphicsContext.current
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            for p in pages {
                cg.beginPDFPage(nil)
                cg.saveGState()
                cg.translateBy(x: 0, y: page.size.height)
                cg.scaleBy(x: 1, y: -1)
                if p.scale < 1 {  // an oversized line: shrink around the top-left corner of the body
                    cg.translateBy(x: origin.x, y: origin.y)
                    cg.scaleBy(x: p.scale, y: p.scale)
                    cg.translateBy(x: -origin.x, y: -origin.y)
                }
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                layout.drawBackground(forGlyphRange: p.glyphs, at: origin)
                layout.drawGlyphs(forGlyphRange: p.glyphs, at: origin)
                NSGraphicsContext.current = previous
                cg.restoreGState()
                cg.endPDFPage()
            }
        }
        if let outline { CGPDFContextSetOutline(cg, outline as CFDictionary) }
        cg.closePDF()
        return pdf as Data
    }

    /// Headings → a Core Graphics outline dictionary (Title / Destination = 1-based page / DestinationRect / Children),
    /// nested by level.
    private static func outline(storage: NSTextStorage, layout: NSLayoutManager, pages: [WordPage],
                                page: WordPageLayout) -> NSDictionary? {
        final class Node {
            let level: Int
            let info: [String: Any]
            var children: [Node] = []
            init(level: Int, info: [String: Any]) { self.level = level; self.info = info }
            var dictionary: NSDictionary {
                var d = info
                if !children.isEmpty { d["Children"] = children.map(\.dictionary) }
                return d as NSDictionary
            }
        }
        var pageOf: [ObjectIdentifier: Int] = [:]
        for (i, p) in pages.enumerated() { pageOf[ObjectIdentifier(p.container)] = i }
        let root = Node(level: 0, info: [:])
        var stack = [root]
        let ns = storage.string as NSString
        storage.enumerateAttribute(headingKey, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let level = value as? Int else { return }
            let title = ns.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            guard !title.isEmpty else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            guard glyph < layout.numberOfGlyphs,
                  let container = layout.textContainer(forGlyphAt: glyph, effectiveRange: nil),
                  let index = pageOf[ObjectIdentifier(container)] else { return }
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let top = CGRect(x: page.margin, y: page.size.height - page.margin - line.minY, width: 0, height: 0)
            let node = Node(level: level, info: ["Title": String(title.prefix(200)), "Destination": index + 1,
                                                 "DestinationRect": top.dictionaryRepresentation])
            while let last = stack.last, last !== root, last.level >= level { stack.removeLast() }
            stack.last?.children.append(node)
            stack.append(node)
        }
        return root.children.isEmpty ? nil : root.dictionary
    }

    // MARK: - Headings and pictures

    private struct Paragraph { var range: NSRange; var key: String; var inTable: Bool }

    /// Letters and digits only, so list markers, tabs and spacing differences between the XML and the import don't matter.
    private static func matchKey(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
                && $0 != "\u{FFFC}" && $0 != "\u{200B}"
        }))
    }

    private static func paragraphs(of text: NSAttributedString) -> [Paragraph] {
        let ns = text.string as NSString
        var out: [Paragraph] = []
        var i = 0
        while i < ns.length {
            let r = ns.paragraphRange(for: NSRange(location: i, length: 0))
            let style = text.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle
            out.append(Paragraph(range: r, key: matchKey(ns.substring(with: r)), inTable: !(style?.textBlocks.isEmpty ?? true)))
            i = NSMaxRange(r)
        }
        return out
    }

    /// Marks heading paragraphs with `headingKey` (and gives style-only headings a heading look, since the importer
    /// drops styles), then inserts the pictures the importer skipped.
    private static func enrich(_ text: NSMutableAttributedString, package: WordPackageInfo, zip: WordZip, maxImage: CGSize) {
        let paras = paragraphs(of: text)
        let body = bodyFontSize(text)
        // Align XML paragraphs with imported ones by their text, in order.
        var map: [Int: Int] = [:]
        var j = 0
        for (i, xp) in package.paragraphs.enumerated() {
            let key = matchKey(xp.text)
            guard !key.isEmpty else { continue }
            var k = j
            while k < min(paras.count, j + 40) {
                if paras[k].key == key || (paras[k].key.hasSuffix(key) && paras[k].key.count <= key.count + 4) {
                    map[i] = k; j = k + 1; break
                }
                k += 1
            }
        }

        var styled = 0
        for (i, xp) in package.paragraphs.enumerated() {
            guard let k = map[i], let level = package.headingLevel(of: xp) else { continue }
            styled += 1
            let font = package.styleFont(xp.styleID)
            let size = font.size ?? [20, 16, 14, 13, 12, 12][level - 1] * body / 12
            applyHeadingLook(text, range: paras[k].range, size: size, bold: font.bold ?? true, body: body)
            text.addAttribute(headingKey, value: level, range: trimmed(paras[k].range, in: text))
        }
        if styled == 0 { markLookalikeHeadings(text, paragraphs: paras, body: body) }

        // Pictures: into the matched paragraph, or for picture-only paragraphs the matching empty one between neighbours.
        var inserts: [(location: Int, image: NSImage, size: CGSize, ownLine: Bool)] = []
        let mapped = map.keys.sorted()
        for (i, xp) in package.paragraphs.enumerated() where !xp.pictures.isEmpty {
            let k: Int
            if let m = map[i] { k = m } else {
                let before = mapped.last { $0 < i }, after = mapped.first { $0 > i }
                let ja = before.flatMap { map[$0] } ?? -1
                if let b = before, let a = after, let jb = map[a], a - b == jb - ja { k = ja + (i - b) } else { k = ja + 1 }
            }
            guard k >= 0, k < paras.count else { continue }
            if text.containsAttachments(in: paras[k].range) { continue }
            for pic in xp.pictures {
                guard let part = package.images[pic.relID], let data = zip.data(part), let image = NSImage(data: data) else { continue }
                var size = pic.size ?? image.size
                guard size.width > 0, size.height > 0 else { continue }
                let scale = min(1, maxImage.width / size.width, maxImage.height / size.height)
                size = CGSize(width: size.width * scale, height: size.height * scale)
                inserts.append((paras[k].range.location, image, size, ownLine: !paras[k].key.isEmpty))
            }
        }
        for ins in inserts.reversed() {
            let attachment = NSTextAttachment()
            attachment.image = ins.image
            attachment.bounds = CGRect(origin: .zero, size: ins.size)
            let piece = NSMutableAttributedString(attachment: attachment)
            if ins.ownLine { piece.append(NSAttributedString(string: "\n")) }
            if ins.location < text.length {
                piece.addAttributes([.paragraphStyle: text.attribute(.paragraphStyle, at: ins.location, effectiveRange: nil)
                    ?? NSParagraphStyle.default], range: NSRange(location: 0, length: piece.length))
            }
            text.insert(piece, at: ins.location)
        }
    }

    private static func trimmed(_ r: NSRange, in text: NSAttributedString) -> NSRange {
        let ns = text.string as NSString
        var end = NSMaxRange(r)
        while end > r.location, let u = UnicodeScalar(ns.character(at: end - 1)),
              CharacterSet.whitespacesAndNewlines.contains(u) || CharacterSet.controlCharacters.contains(u) { end -= 1 }
        return NSRange(location: r.location, length: max(0, end - r.location))
    }

    private static func applyHeadingLook(_ text: NSMutableAttributedString, range: NSRange, size: CGFloat, bold: Bool, body: CGFloat) {
        text.enumerateAttribute(.font, in: range) { value, r, _ in
            let font = (value as? NSFont) ?? .systemFont(ofSize: body)
            guard font.pointSize <= body + 0.5 else { return }  // direct formatting already makes it stand out
            var descriptor = font.fontDescriptor
            if bold { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.bold)) }
            text.addAttribute(.font, value: NSFont(descriptor: descriptor, size: size) ?? font, range: r)
        }
        // Style spacing is dropped by the importer too: give the heading some air above and below.
        if let style = (text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle, style.textBlocks.isEmpty {
            style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, size * 0.6)
            style.paragraphSpacing = max(style.paragraphSpacing, size * 0.25)
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    /// The most common font size, weighted by characters.
    private static func bodyFontSize(_ text: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { v, r, _ in
            counts[((v as? NSFont)?.pointSize ?? 12).rounded(), default: 0] += r.length
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }

    /// Documents without heading styles: short single-line paragraphs, all bold and clearly larger than body text.
    /// Distinct sizes, largest first, become levels 1–3.
    private static func markLookalikeHeadings(_ text: NSMutableAttributedString, paragraphs: [Paragraph], body: CGFloat) {
        var found: [(range: NSRange, size: CGFloat)] = []
        for p in paragraphs where !p.inTable && !p.key.isEmpty && p.key.count <= 120 {
            let r = trimmed(p.range, in: text)
            guard r.length > 0 else { continue }
            var minSize = CGFloat.greatestFiniteMagnitude, allBold = true
            text.enumerateAttribute(.font, in: r) { v, _, _ in
                let f = (v as? NSFont) ?? .systemFont(ofSize: 12)
                minSize = min(minSize, f.pointSize)
                if !f.fontDescriptor.symbolicTraits.contains(.bold) { allBold = false }
            }
            if (allBold && minSize >= body * 1.15) || minSize >= body * 1.5 { found.append((r, minSize.rounded())) }
        }
        let sizes = Array(Set(found.map(\.size))).sorted(by: >)
        for f in found {
            let level = min(3, (sizes.firstIndex(of: f.size) ?? 2) + 1)
            text.addAttribute(headingKey, value: level, range: f.range)
        }
    }

    // MARK: - Default font and tables

    /// The importer sets Times on runs that name no font; Word's default is a sans, so those become the system font
    /// (same size, bold and italic kept).
    private static func useSystemFontForUnsetRuns(_ text: NSMutableAttributedString) {
        var fixes: [(NSRange, NSFont)] = []
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { v, r, _ in
            let font = v as? NSFont
            guard font == nil || font!.familyName == "Times" else { return }
            let size = font?.pointSize ?? 12
            let traits = font?.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) ?? []
            let system = NSFont.systemFont(ofSize: size)
            fixes.append((r, NSFont(descriptor: system.fontDescriptor.withSymbolicTraits(traits), size: size) ?? system))
        }
        for (r, f) in fixes { text.addAttribute(.font, value: f, range: r) }
    }

    /// Table cells: 3 × 6 pt padding and a 0.5 pt light-grey border; paragraphs with no spacing get 6 pt below, so a
    /// table doesn't touch the line above it.
    private static func styleTables(_ text: NSMutableAttributedString) {
        let border = NSColor(srgbRed: 0xC8 / 255.0, green: 0xC8 / 255.0, blue: 0xC8 / 255.0, alpha: 1)
        var fixes: [(NSRange, NSParagraphStyle)] = []
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { v, r, _ in
            guard let style = (v as? NSParagraphStyle ?? .default).mutableCopy() as? NSMutableParagraphStyle else { return }
            if style.textBlocks.isEmpty {
                guard style.paragraphSpacing == 0, style.paragraphSpacingBefore == 0 else { return }
                style.paragraphSpacing = 6
            } else {
                for block in style.textBlocks {
                    for edge in [NSRectEdge.minX, .maxX] { block.setWidth(6, type: .absoluteValueType, for: .padding, edge: edge) }
                    for edge in [NSRectEdge.minY, .maxY] { block.setWidth(3, type: .absoluteValueType, for: .padding, edge: edge) }
                    if block.width(for: .border, edge: .minX) > 0 || block.width(for: .border, edge: .minY) > 0 {
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(border)
                    }
                }
            }
            fixes.append((r, style))
        }
        for (r, s) in fixes { text.addAttribute(.paragraphStyle, value: s, range: r) }
    }

    // MARK: - Printed-page colours

    /// Black on white whatever the Mac's appearance: text without a colour (or with a dynamic system colour) is set to
    /// black, dynamic backgrounds are dropped. Colours the document chose itself stay.
    private static func forcePrintColors(_ text: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: text.length)
        var fixes: [(NSRange, NSColor?)] = []
        text.enumerateAttribute(.foregroundColor, in: all) { v, r, _ in
            if let c = v as? NSColor, c.type != .catalog { return }
            fixes.append((r, .black))
        }
        for (r, c) in fixes { text.addAttribute(.foregroundColor, value: c ?? .black, range: r) }
        var drops: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: all) { v, r, _ in
            if let c = v as? NSColor, c.type == .catalog { drops.append(r) }
        }
        for r in drops { text.removeAttribute(.backgroundColor, range: r) }
    }
}

/// TextKit 1 draws bare glyph ids, and the PDF context then guesses each glyph's character from the font's cmap. CJK
/// fonts share glyphs between ideographs and Kangxi radicals (文 / ⽂ U+2F42), so the guess is often wrong and the
/// PDF text (search, quotes, copy) gets radicals. Glyphs of CJK and other wide characters are therefore drawn through
/// Core Text with their real character, which records the right mapping; everything else takes the normal path.
nonisolated final class WordLayoutManager: NSLayoutManager {
    private struct GlyphKey: Hashable { let font: String; let glyph: CGGlyph }
    private var wide: [GlyphKey: String] = [:]
    private static let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)

    /// Call after layout (font substitution has then been applied to the text storage).
    func indexWideGlyphs() {
        guard let storage = textStorage else { return }
        let ns = storage.string as NSString
        var i = 0
        while i < ns.length {
            let unit = ns.character(at: i)
            guard unit >= 0x2E80 else { i += 1; continue }
            let range = ns.rangeOfComposedCharacterSequence(at: i)
            if !(0xF8FF >= unit && unit >= 0xE000), !(unit == 0xFFFC),
               let font = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont {
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                if glyphs.length == 1 {
                    wide[GlyphKey(font: font.fontName, glyph: cgGlyph(at: glyphs.location))] = ns.substring(with: range)
                }
            }
            i = NSMaxRange(range)
        }
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count: Int,
                               font: NSFont, textMatrix: CGAffineTransform,
                               attributes: [NSAttributedString.Key: Any] = [:], in cg: CGContext) {
        guard !wide.isEmpty else {
            return super.showCGGlyphs(glyphs, positions: positions, count: count, font: font, textMatrix: textMatrix,
                                      attributes: attributes, in: cg)
        }
        let name = font.fontName
        var start = 0
        for i in 0..<count {
            guard let character = wide[GlyphKey(font: name, glyph: glyphs[i])] else { continue }
            if i > start {
                super.showCGGlyphs(glyphs + start, positions: positions + start, count: i - start, font: font,
                                   textMatrix: textMatrix, attributes: attributes, in: cg)
            }
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: character, attributes: [.font: font, Self.fromContext: true]))
            cg.textMatrix = textMatrix
            cg.textPosition = positions[i]
            CTLineDraw(line, cg)
            start = i + 1
        }
        if count > start {
            super.showCGGlyphs(glyphs + start, positions: positions + start, count: count - start, font: font,
                               textMatrix: textMatrix, attributes: attributes, in: cg)
        }
    }
}
