import Foundation
import ReaderCore
import SwiftUI

/// Renders an answer: block structure from `MarkdownBlocks`, inline styling from AttributedString.
struct MarkdownView: View {
    let text: String
    /// A verified quote link was clicked (`QuoteLink` segment index).
    var onQuote: ((Int) -> Void)?
    /// Set for a finished answer: text blocks then render in a selectable AppKit text view, and the words the
    /// user selects are reported here (they become the quote in the input).
    var onSelect: ((String) -> Void)?

    /// Height of the streaming layout, measured. When the answer finishes and the selectable text view takes over, the
    /// block keeps this height for a moment, then eases to its own: the swap itself never moves what is below.
    @State private var streamedHeight: CGFloat?
    @State private var released = false

    /// Chinese text needs more air between lines than Latin text.
    private var answerLineSpacing: CGFloat {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } ? 5 : 3
    }

    /// Parsed once per text (a finished message re-renders without re-parsing).
    private var blocks: [MarkdownBlock] {
        let key = text as NSString
        if let hit = Self.blockCache.object(forKey: key) { return hit.value }
        let parsed = MarkdownBlocks.parse(text)
        Self.blockCache.setObject(BlocksBox(parsed), forKey: key)
        return parsed
    }

    private static let blockCache: NSCache<NSString, BlocksBox> = {
        let cache = NSCache<NSString, BlocksBox>()
        cache.countLimit = 64
        return cache
    }()

    private final class BlocksBox {
        let value: [MarkdownBlock]
        init(_ value: [MarkdownBlock]) { self.value = value }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let onSelect {
                ForEach(Array(Self.runs(blocks).enumerated()), id: \.offset) { _, run in
                    switch run {
                    case .text(let blocks):
                        SelectableText(blocks: blocks, lineSpacing: answerLineSpacing, onQuote: onQuote, onSelect: onSelect)
                    case .visual(let block):
                        blockView(block)
                    }
                }
            } else {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { if onSelect == nil { streamedHeight = $0 } }
        .frame(minHeight: onSelect != nil && !released ? streamedHeight : nil, alignment: .top)
        .task(id: onSelect != nil) {
            guard onSelect != nil else { released = false; return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { released = true }
        }
        .pointerStyle(onSelect == nil && text.contains(QuoteLink.scheme + ":") ? .link : nil)
        .environment(\.openURL, OpenURLAction { url in
            if let index = QuoteLink.segmentIndex(from: url) {
                onQuote?(index)
                return .handled
            }
            return .systemAction
        })
    }

    private enum Run {
        case text([MarkdownBlock])
        case visual(MarkdownBlock)
    }

    /// Text blocks grouped into runs, with each picture standing between them.
    private static func runs(_ blocks: [MarkdownBlock]) -> [Run] {
        var out: [Run] = []
        var current: [MarkdownBlock] = []
        for block in blocks {
            if case .visual = block {
                if !current.isEmpty { out.append(.text(current)); current = [] }
                out.append(.visual(block))
            } else {
                current.append(block)
            }
        }
        if !current.isEmpty { out.append(.text(current)) }
        return out
    }

    /// A trailing " (p.12)" / " (D2 p.3)" of a verified quote link.
    private static let pageTag = /\s*\((?:(D\d+) )?p\.(\d+)\)$/

    /// Styled inline text per block, so a streaming answer (redrawn every 50 ms) parses only its newest block.
    private static let inlineCache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 600
        return cache
    }()

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private func inline(_ s: String) -> Text {
        // The page-tag label follows the app language, so it is part of the key.
        let key = (L10n.tr("p.%d", 0) + "\u{0}" + s) as NSString
        if let hit = Self.inlineCache.object(forKey: key) { return Text(hit.value) }
        guard let styled = Self.styledInline(s) else { return Text(s) }
        Self.inlineCache.setObject(Box(styled), forKey: key)
        return Text(styled)
    }

    private static func styledInline(_ s: String) -> AttributedString? {
        if var attributed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            // Quote links: the full quote in primary text with a thin dotted accent underline; the page
            // tag is its own small secondary run (same link).
            let links = attributed.runs.compactMap { run -> (Range<AttributedString.Index>, URL)? in
                guard let url = run.link, url.scheme == QuoteLink.scheme else { return nil }
                return (run.range, url)
            }
            for (range, url) in links.reversed() {
                let whole = String(attributed[range].characters)
                var quoteRange = range
                if let m = whole.firstMatch(of: pageTag) {
                    let cut = attributed.index(range.lowerBound, offsetByCharacters: whole.distance(from: whole.startIndex, to: m.range.lowerBound))
                    quoteRange = range.lowerBound..<cut
                    let doc = m.output.1.map { "\($0) " } ?? ""
                    let label = L10n.tr("p.%d", Int(m.output.2) ?? 0)
                    var t = AttributedString("\u{00A0}" + doc + label)
                    t.link = url
                    t.foregroundColor = Color.secondary
                    t.font = .caption.monospacedDigit()
                    t.underlineStyle = nil
                    attributed.replaceSubrange(cut..<range.upperBound, with: t)
                }
                attributed[quoteRange].foregroundColor = Color.primary
                attributed[quoteRange].underlineStyle = Text.LineStyle(pattern: .dot, color: Color.accentColor.opacity(0.7))
            }
            return attributed
        }
        return nil
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let t):
            inline(t).font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 6) // 16 pt above a heading in all, so it reads apart from a bold lead-in
        case .paragraph(let t):
            inline(t).lineSpacing(answerLineSpacing)
        case .list(let ordered, let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ordered ? "\(i + 1)." : "\u{2022}").foregroundStyle(.secondary)
                            .frame(minWidth: 14, alignment: .trailing)
                        inline(item).lineSpacing(answerLineSpacing)
                    }
                }
            }
        case .code(let code):
            Text(code).font(.callout.monospaced())
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        case .visual(let kind, let source):
            VisualBlockView(kind: kind, source: source)
        case .quote(let t):
            // Same card as the quote card: primary 0.05, radius 8, padding 10, a 2 pt neutral bar.
            inline(t).foregroundStyle(.secondary)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.secondary.opacity(0.45)).frame(width: 2)
                        .clipShape(RoundedRectangle(cornerRadius: 1)).padding(.vertical, 4)
                }
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            inline(cell).fontWeight(r == 0 ? .semibold : .regular)
                        }
                    }
                }
            }
        }
    }
}
