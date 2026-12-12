import SwiftUI

// One place for every clickable look (design.md D15, D22, D23; code.md C18). Owner decisions 2026-12-12:
// anything the user clicks or chooses looks like a button, never a line of small text; one coloured button
// per block; everything else small and grey so the app stays quiet.

/// The one coloured button of a block or screen: the main next step (Connect, Use, Start, Next).
struct PrimaryActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 28)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor)
                    .brightness(configuration.isPressed ? -0.18 : 0)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

extension ButtonStyle where Self == PrimaryActionButtonStyle {
    /// The one coloured button of a block (D23).
    static var primaryAction: PrimaryActionButtonStyle { PrimaryActionButtonStyle() }
}

extension View {
    /// Every other action: a small grey rounded button (D15). Use it for Translate, Explain, Retry, Undo, Open
    /// Settings…, Download and the like.
    func quietAction() -> some View {
        buttonStyle(.bordered).controlSize(.small)
    }
}

/// Show/hide toggle (More / Less, Thought for N s): a small chevron with an optional grey title, never a link.
struct RevealChevron: View {
    @Binding var isExpanded: Bool
    var title: String? = nil

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 4) {
                if let title { Text(title) }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? (isExpanded ? L10n.tr("Show less") : L10n.tr("Show more")))
    }
}

/// The one "message + action" block (D22): a quiet line of text on the left, its button(s) on the right, in a soft
/// rounded box. Give the main step `.primaryAction` and the rest `.quietAction()`.
struct ActionBlock<Actions: View>: View {
    let message: String
    var systemImage: String? = nil
    /// false inside a container that already draws its own bar or box (never a box inside a box, D22).
    var framed = true
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(.secondary)
            }
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            HStack(spacing: 6) { actions }
        }
        .padding(.horizontal, framed ? 12 : 0)
        .padding(.vertical, framed ? 8 : 0)
        .background(framed ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
