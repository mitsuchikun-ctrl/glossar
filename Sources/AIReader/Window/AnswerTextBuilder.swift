import AppKit
import ReaderCore

/// Builds the AppKit text of a run of answer blocks, styled like `MarkdownView`'s SwiftUI rendering
/// (same fonts, line spacing, dotted quote-link underline and page tags).
enum AnswerTextBuilder {
    /// Gap between blocks (the SwiftUI path uses 10 pt of VStack spacing).
    private static let blockGap: CGFloat = 10

    private static let pageTag = /\s*\((?:(D\d+) )?p\.(\d+)\)$/

    static func build(_ blocks: [MarkdownBlock], lineSpacing: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for block in blocks {
            let first = out.length == 0
            let before: CGFloat = first ? 0 : blockGap
            let piece: NSMutableAttributedString
            switch block {
            case .heading(let level, let t):
                let font = level <= 2 ? NSFont.preferredFont(forTextStyle: .headline)
                                      : bold(NSFont.preferredFont(forTextStyle: .subheadline))
                piece = inline(t, font: font, color: .labelColor)
                style(piece, lineSpacing: lineSpacing, before: first ? 0 : before + 6) // 16 pt above a heading
            case .paragraph(let t):
                piece = inline(t, font: .preferredFont(forTextStyle: .body), color: .labelColor)
                style(piece, lineSpacing: lineSpacing, before: before)
            case .list(let ordered, let items):
                piece = NSMutableAttributedString()
                for (i, item) in items.enumerated() {
                    let line = NSMutableAttributedString()
                    line.append(NSAttributedString(string: "\t" + (ordered ? "\(i + 1)." : "\u{2022}") + "\t", attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.secondaryLabelColor,
                    ]))
                    line.append(inline(item, font: .preferredFont(forTextStyle: .body), color: .labelColor))
                    if i < items.count - 1 { line.append(NSAttributedString(string: "\n")) }
                    let p = NSMutableParagraphStyle()
                    p.lineSpacing = lineSpacing
                    p.tabStops = [NSTextTab(textAlignment: .right, location: 14), NSTextTab(textAlignment: .left, location: 20)]
                    p.defaultTabInterval = 20
                    p.headIndent = 20
                    p.paragraphSpacingBefore = i == 0 ? before : 4
                    line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
                    piece.append(line)
                }
            case .code(let code):
                let font = NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
                piece = NSMutableAttributedString(string: code, attributes: [
                    .font: font, .foregroundColor: NSColor.labelColor,
                ])
                let block = NSTextBlock()
                block.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.5)
                block.setWidth(8, type: .absoluteValueType, for: .padding)
                style(piece, lineSpacing: 2, before: before, block: block)
            case .quote(let t):
                piece = inline(t, font: .preferredFont(forTextStyle: .body), color: .secondaryLabelColor)
                let block = NSTextBlock()
                block.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
                block.setBorderColor(.tertiaryLabelColor, for: .minX)
                block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
                style(piece, lineSpacing: lineSpacing, before: before, block: block)
            case .table(let rows):
                piece = table(rows, before: before)
            case .visual:
                continue // drawn by `VisualBlockView`, never part of a text run
            }
            if !first { out.append(NSAttributedString(string: "\n")) }
            out.append(piece)
        }
        return out
    }

    /// Whole-range paragraph style; `before` applies to the first paragraph only.
    private static func style(_ s: NSMutableAttributedString, lineSpacing: CGFloat, before: CGFloat, block: NSTextBlock? = nil) {
        let rest = NSMutableParagraphStyle()
        rest.lineSpacing = lineSpacing
        if let block { rest.textBlocks = [block] }
        s.addAttribute(.paragraphStyle, value: rest, range: NSRange(location: 0, length: s.length))
        let ns = s.string as NSString
        let firstEnd = ns.rangeOfCharacter(from: .newlines).location
        let range = NSRange(location: 0, length: firstEnd == NSNotFound ? s.length : firstEnd + 1)
        let head = rest.mutableCopy() as! NSMutableParagraphStyle
        head.paragraphSpacingBefore = before
        s.addAttribute(.paragraphStyle, value: head, range: range)
    }

    private static func table(_ rows: [[String]], before: CGFloat) -> NSMutableAttributedString {
        let columns = rows.map(\.count).max() ?? 0
        let out = NSMutableAttributedString()
        guard columns > 0 else { return out }
        let table = NSTextTable()
        table.numberOfColumns = columns
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setWidth(c == columns - 1 ? 0 : 12, type: .absoluteValueType, for: .padding, edge: .maxX)
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                if r == 0 && c == 0 { p.paragraphSpacingBefore = before }
                let base = NSFont.preferredFont(forTextStyle: .body)
                let cell = inline(c < row.count ? row[c] : "", font: r == 0 ? semibold(base) : base, color: .labelColor)
                cell.append(NSAttributedString(string: "\n"))
                cell.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: cell.length))
                out.append(cell)
            }
        }
        // The text view adds its own newline between blocks; drop the table's last one.
        out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        return out
    }

    // MARK: Inline

    private static func bold(_ f: NSFont) -> NSFont { NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
    private static func semibold(_ f: NSFont) -> NSFont { NSFont.systemFont(ofSize: f.pointSize, weight: .semibold) }

    /// Bold / italic / code / links from inline Markdown. Quote links get the primary color and a thin dotted
    /// accent underline; their page tag is a separate small secondary run with the same link.
    static func inline(_ s: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        guard let attributed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        }
        for run in attributed.runs {
            var text = String(attributed[run.range].characters)
            var f = font
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { f = bold(f) }
                if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.code) { f = NSFont.monospacedSystemFont(ofSize: f.pointSize, weight: .regular) }
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color]
            if run.strikethroughStyle != nil { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            guard let url = run.link else {
                out.append(NSAttributedString(string: text, attributes: attrs))
                continue
            }
            attrs[.link] = url
            guard url.scheme == QuoteLink.scheme else {
                attrs[.foregroundColor] = NSColor.controlAccentColor
                out.append(NSAttributedString(string: text, attributes: attrs))
                continue
            }
            var tag: NSAttributedString?
            if let m = text.firstMatch(of: pageTag) {
                let label = L10n.tr("p.%d", Int(m.output.2) ?? 0)
                let doc = m.output.1.map { "\($0) " } ?? ""
                tag = NSAttributedString(string: "\u{00A0}" + doc + label, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor, .link: url,
                ])
                text = String(text[..<m.range.lowerBound])
            }
            attrs[.foregroundColor] = NSColor.labelColor
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
            attrs[.underlineColor] = NSColor.controlAccentColor.withAlphaComponent(0.7)
            out.append(NSAttributedString(string: text, attributes: attrs))
            if let tag { out.append(tag) }
        }
        return out
    }
}
