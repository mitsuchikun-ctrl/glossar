import ReaderCore
import SwiftUI

/// "Session memory · N": the short notes the AI recorded while answering. Quiet: absent when empty,
/// collapsed until opened. Notes live in RAM only and go away with the last tab of the topic.
/// The header stays pinned; the notes scroll in a clipped area of at most `maxNotesHeight`.
struct SessionMemoryView: View {
    let model: ReaderModel
    /// min(168 pt, 35 % of the sidebar), set by the sidebar.
    var maxNotesHeight: CGFloat = 168
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let notes = model.topic.memory.notes
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Button {
                    withAnimation(Motion.quick) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .accessibilityHidden(true)
                        Text(L10n.tr("Session memory \u{00B7} %d", notes.count))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityAddTraits(.isHeader)
                if expanded {
                    ClippedScroll(maxHeight: maxNotesHeight) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(notes) { note in
                                MemoryRow(note: note, model: model)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                    .clipped()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
        }
    }
}

private struct MemoryRow: View {
    let note: MemoryNote
    let model: ReaderModel
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(note.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let page = note.page { pageLink(page: page) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                withAnimation(Motion.quick) { model.topic.memory.remove(id: note.id) }
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .opacity(hovering ? 1 : 0) // only on row hover; still reachable by keyboard and VoiceOver
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
            .help(L10n.tr("Remove note"))
            .accessibilityLabel(L10n.tr("Remove note"))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private func pageLink(page: Int) -> some View {
        let other = note.document != nil && note.document != model.handle
        let label = other && note.documentName != nil
            ? L10n.tr("%@ \u{00B7} p.%d", note.documentName ?? "", page)
            : L10n.tr("p.%d", page)
        if let doc = note.document, model.topic.isOpen(doc) {
            PageTag(label: label) { model.topic.revealPage(document: doc, pageIndex: page - 1) }
        } else {
            Text(label).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct PageTag: View {
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(label, action: action)
            .buttonStyle(.plain)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(hovering ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            .onHover { hovering = $0 }
    }
}
