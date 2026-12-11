import ReaderCore
import SwiftUI

/// "About this document": a quiet first card in an empty chat once prep is done (IDEAS.md §4b, U11). Shows the prep
/// overview when there is one (no extra model call); small files have none, so the card offers a one-click
/// Summarize that asks in the chat instead. Never blocks anything; dismissed for this document until the app quits.
/// Hosted by SidebarView above the empty chat (hook requested from the main session).
struct OpeningSummaryCard: View {
    let model: ReaderModel
    @State private var overview: String?
    @State private var expanded = false
    @State private var dismissedToken = 0

    private var session: ChatSession { model.session }

    /// Documents whose card was closed this run (RAM only).
    private static var dismissed: Set<String> = []
    private var dismissKey: String { session.documentKey ?? "session-\(ObjectIdentifier(session).hashValue)" }

    private var isVisible: Bool {
        _ = dismissedToken
        return session.messages.isEmpty && !session.isPreparing && model.loadState == .ready
            && SettingsStore.shared.isConfigured && model.hasTextLayer && !Self.dismissed.contains(dismissKey)
    }

    var body: some View {
        Group {
            if isVisible { card.transition(.opacity) }
        }
        .task(id: session.isPreparing) {
            guard !session.isPreparing else { return }
            let text = await model.documentPrep?.snapshot()?.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
            overview = (text?.isEmpty ?? true) ? nil : text
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.tr("About this document")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    Self.dismissed.insert(dismissKey)
                    dismissedToken += 1
                } label: {
                    Image(systemName: "xmark").fontWeight(.semibold)
                }
                .buttonStyle(.quietIcon)
                .padding(.vertical, -4) // the hit area must not make the header taller
                .help(L10n.tr("Hide"))
                .accessibilityLabel(L10n.tr("Hide"))
            }
            if let overview {
                Text(overview)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(expanded ? nil : 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button(expanded ? L10n.tr("Less") : L10n.tr("More")) { expanded.toggle() }
                    .revealLink()
            } else {
                Button {
                    session.askDocumentSummary()
                } label: {
                    Label(L10n.tr("Summarize"), systemImage: "text.alignleft")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L10n.tr("Ask for a 3-line summary and key terms"))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("About this document"))
    }
}
