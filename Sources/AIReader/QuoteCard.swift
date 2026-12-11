import AppKit
import ReaderCore
import SwiftUI

/// A quote (D20): plain indented secondary text with a thin leading rule and no fill. `lines`: 3 in the input, 2 in history.
struct QuoteCard: View {
    let quote: QuoteRef
    var lines = 3
    var showMeta = false
    var onRemove: (() -> Void)?
    /// Box and ask: clicking the thumbnail jumps to the box (page 0-based, rect in page space).
    var onReveal: ((Int, CGRect) -> Void)?
    @Environment(\.readerModel) private var readerModel
    /// A long quote opens in place when clicked (instead of a tooltip).
    @State private var expanded = false
    /// A restored chat saves no pictures: the thumbnail is drawn again from the document.
    @State private var redrawn: NSImage?

    /// Longer than this many characters per line it is probably cut off, so clicking expands it.
    private var isLong: Bool { quote.text.count > lines * 40 || quote.text.contains("\n") }

    var body: some View {
        if case .area(let page, let rect, let png, _) = quote.source {
            areaCard(page: page, rect: rect, png: png)
        } else {
            textCard
        }
    }

    /// A boxed area: thumbnail (at most 64 pt tall, 6 pt radius) with "Area · p.3" and the text inside, if any.
    private func areaCard(page: Int, rect: CGRect, png: Data) -> some View {
        let label = L10n.tr("Area \u{00B7} p.%d", page + 1)
        return HStack(alignment: .top, spacing: 10) {
            Button { onReveal?(page, rect) } label: {
                Group {
                    if let image = NSImage(data: png) ?? redrawn {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "rectangle.dashed").font(.title3).foregroundStyle(.secondary).frame(width: 40, height: 40)
                    }
                }
                .frame(maxWidth: 140, maxHeight: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .disabled(onReveal == nil)
            .task(id: png.isEmpty) {
                guard png.isEmpty, redrawn == nil, let render = readerModel?.session.renderArea,
                      let data = await render(page, rect)?.thumbnail else { return }
                redrawn = NSImage(data: data)
            }
            .help(L10n.tr("Show this area on the page"))
            .accessibilityLabel(label)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundStyle(.tertiary)
                if !quote.text.isEmpty {
                    quoteText
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").fontWeight(.semibold) }
                    .buttonStyle(.quietIcon)
                    .padding(-4) // hit area grows outward, the card keeps its size
                    .help(L10n.tr("Remove quote")).accessibilityLabel(L10n.tr("Remove quote"))
            }
        }
        .quoteRule()
    }

    private var textCard: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                quoteText
                if showMeta {
                    HStack(spacing: 4) {
                        if quote.isFromAnswer { Image(systemName: "text.bubble").accessibilityHidden(true) }
                        Text(meta)
                    }
                    .font(.caption).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine) // the text only: the remove button stays separate
            .accessibilityLabel(L10n.tr("Quoted text: %@", quote.text))
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").fontWeight(.semibold)
                }
                .buttonStyle(.quietIcon)
                .padding(-4) // hit area grows outward, the card keeps its size
                .help(L10n.tr("Remove quote"))
                .accessibilityLabel(L10n.tr("Remove quote"))
            }
        }
        .quoteRule()
    }

    /// The quoted words: `lines` lines, cut at the end. A long quote is a plain Button (keyboard + VoiceOver) that opens it in place.
    /// A short quote is plain text: a disabled Button would grey it out.
    @ViewBuilder private var quoteText: some View {
        if isLong {
            Button {
                withAnimation(Motion.reduce ? nil : Motion.quick) { expanded.toggle() }
            } label: { quoteLabel.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(expanded ? L10n.tr("Click to show less") : L10n.tr("Click to show the whole quote"))
            .accessibilityLabel(quote.text)
            .accessibilityHint(expanded ? L10n.tr("Show less") : L10n.tr("Show the whole quote"))
            .accessibilityValue(expanded ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
        } else {
            quoteLabel
        }
    }

    private var quoteLabel: some View {
        Text(quote.text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(expanded ? nil : lines)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var meta: String {
        var s = quote.isFromAnswer
            ? (quote.wordCount == 1 ? L10n.tr("From answer \u{00B7} %d word", quote.wordCount)
                                    : L10n.tr("From answer \u{00B7} %d words", quote.wordCount))
            : quote.wordCount == 1
            ? L10n.tr("Page %d \u{00B7} %d word", quote.pageIndex + 1, quote.wordCount)
            : L10n.tr("Page %d \u{00B7} %d words", quote.pageIndex + 1, quote.wordCount)
        if quote.wasCut { s += " \u{00B7} " + L10n.tr("Long selection: first part will be sent.") }
        return s
    }
}

private extension View {
    /// Indent 10 pt behind a 1.5 pt neutral rule on the leading edge; no background.
    func quoteRule() -> some View {
        padding(.leading, 10)
            .padding(.vertical, 2)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.45)).frame(width: 1.5)
            }
    }
}
