import AppKit
import ReaderCore

// OWNER: Stage 6 Worker 2 (Share export). Rich text for other apps: fixed black-on-white colors (never the
// sidebar's dynamic colors, which would paste as white text from Dark Mode), plain indents instead of text blocks,
// so Word, Pages, Notes, Mail and Feishu Docs all keep bold, quotes, links and pictures.

enum ShareRichText {
    /// `images[i]` = PNG of the i-th picture (`ShareMarkdown.visuals`), placed inline as an attachment; pictures
    /// without one are left out.
    static func attributed(_ markdown: String, images: [Int: Data]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var picture = 0
        func add(_ piece: NSAttributedString, spacingBefore: CGFloat) {
            let p = NSMutableAttributedString(attributedString: piece)
            if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont])) }
            if spacingBefore > 0, p.length > 0 {
                let range = NSRange(location: 0, length: 1)
                let style = ((p.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                    ?? paragraph()).mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacingBefore = spacingBefore
                p.addAttribute(.paragraphStyle, value: style, range: range)
            }
            out.append(p)
        }
        for block in MarkdownBlocks.parse(markdown) {
            let gap: CGFloat = out.length == 0 ? 0 : 8
            switch block {
            case .heading(let level, let text):
                let size: CGFloat = level == 1 ? 20 : level == 2 ? 16 : 14
                add(styled(inline(text, font: bold(font(size)), color: textColor), paragraph()), spacingBefore: gap + 4)
            case .paragraph(let text):
                add(styled(inline(text, font: bodyFont, color: textColor), paragraph()), spacingBefore: gap)
            case .list(let ordered, let items):
                let list = NSMutableAttributedString()
                for (i, item) in items.enumerated() {
                    if i > 0 { list.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont])) }
                    let line = NSMutableAttributedString(string: (ordered ? "\(i + 1)." : "\u{2022}") + "\t",
                                                         attributes: [.font: bodyFont, .foregroundColor: textColor])
                    line.append(inline(item, font: bodyFont, color: textColor))
                    let p = paragraph()
                    p.tabStops = [NSTextTab(textAlignment: .left, location: 20)]
                    p.headIndent = 20
                    list.append(styled(line, p))
                }
                add(list, spacingBefore: gap)
            case .code(let code):
                let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                let p = paragraph()
                p.headIndent = 12
                p.firstLineHeadIndent = 12
                add(styled(NSMutableAttributedString(string: code, attributes: [.font: mono, .foregroundColor: textColor]), p),
                    spacingBefore: gap)
            case .quote(let text):
                let p = paragraph()
                p.headIndent = 16
                p.firstLineHeadIndent = 16
                add(styled(inline(text, font: bodyFont, color: quoteColor), p), spacingBefore: gap)
            case .table(let rows):
                let table = NSMutableAttributedString()
                for (r, row) in rows.enumerated() {
                    if r > 0 { table.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont])) }
                    for (c, cell) in row.enumerated() {
                        if c > 0 { table.append(NSAttributedString(string: "\t", attributes: [.font: bodyFont])) }
                        table.append(inline(cell, font: r == 0 ? bold(bodyFont) : bodyFont, color: textColor))
                    }
                }
                let p = paragraph()
                p.tabStops = (1...8).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 120) }
                add(styled(table, p), spacingBefore: gap)
            case .visual(_, let source):
                guard !source.isEmpty else { continue }
                defer { picture += 1 }
                guard let data = images[picture], let piece = attachment(data, name: "Glossar \(picture + 1).png") else { continue }
                add(piece, spacingBefore: gap)
            }
        }
        return out
    }

    // MARK: Pieces

    private static let textColor = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)
    private static let quoteColor = NSColor(srgbRed: 0.38, green: 0.38, blue: 0.4, alpha: 1)
    private static let linkColor = NSColor(srgbRed: 0.0, green: 0.4, blue: 0.85, alpha: 1)
    private static var bodyFont: NSFont { font(13) }

    /// Helvetica Neue reads the same in Word and Pages (the system UI font pastes as ".SF NS"); CJK falls back to PingFang.
    private static func font(_ size: CGFloat) -> NSFont {
        NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)
    }

    private static func bold(_ f: NSFont) -> NSFont { NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }

    private static func paragraph() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        return p
    }

    private static func styled(_ s: NSMutableAttributedString, _ p: NSParagraphStyle) -> NSMutableAttributedString {
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// A PNG as an inline attachment (kept in RTFD), shown at half its pixel size (pictures render at 2×).
    private static func attachment(_ png: Data, name: String) -> NSAttributedString? {
        guard let image = NSImage(data: png), let rep = image.representations.first else { return nil }
        let wrapper = FileWrapper(regularFileWithContents: png)
        wrapper.preferredFilename = name
        let attachment = NSTextAttachment(fileWrapper: wrapper)
        let width = CGFloat(rep.pixelsWide) / 2, height = CGFloat(rep.pixelsHigh) / 2
        let scale = min(1, 520 / max(width, 1))
        attachment.bounds = CGRect(x: 0, y: 0, width: width * scale, height: height * scale)
        return NSAttributedString(attachment: attachment)
    }

    /// Bold / italic / code / strikethrough / links from inline Markdown.
    private static func inline(_ s: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        guard let attributed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        }
        for run in attributed.runs {
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [:]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { f = bold(f) }
                if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.code) { f = NSFont.monospacedSystemFont(ofSize: f.pointSize - 1, weight: .regular) }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            attrs[.font] = f
            attrs[.foregroundColor] = color
            if let url = run.link {
                attrs[.link] = url
                attrs[.foregroundColor] = linkColor
            }
            out.append(NSAttributedString(string: String(attributed[run.range].characters), attributes: attrs))
        }
        return out
    }
}
