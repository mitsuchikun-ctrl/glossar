import ReaderCore
import SwiftUI

/// First launch with nothing set up (U15): what was found on this Mac, as one-click choices. Order: a running
/// local model (private, free), then ready AI bots. No API-key link (owner decision U15). Nothing is used until the user clicks.
struct FoundOnThisMacCard: View {
    @State private var detector = ConnectionDetector.shared
    @Environment(\.openSettings) private var openSettings

    private var settings: SettingsStore { SettingsStore.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !detector.hasChecked {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(L10n.tr("Looking for models on this Mac\u{2026}"))
            } else if detector.readyLocals.isEmpty && detector.readyBots.isEmpty {
                Text(L10n.tr("Start LM Studio or Ollama, or choose a model in Settings."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = serverOffHint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(L10n.tr("Open Settings\u{2026}")) { openSettings() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            } else {
                Text(L10n.tr("Found on this Mac"))
                    .font(.headline)
                // Native choices, all the same weight: none is pushed as "the" answer (U15).
                ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                    ChoiceButton(choice: choice)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await detector.refresh() }
    }

    private struct Choice {
        let title: String
        var detail: String?
        let action: () -> Void
    }

    /// A regular bordered button, leading-aligned; the model name follows on the same line in `.secondary`.
    private struct ChoiceButton: View {
        let choice: Choice

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button(choice.title, action: choice.action)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .accessibilityLabel(L10n.tr("Use %@", [choice.title, choice.detail].compactMap { $0 }.joined(separator: " ")))
                if let detail = choice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail)
                        .accessibilityHidden(true) // already in the button's label
                }
            }
        }
    }

    private var choices: [Choice] {
        let locals = detector.readyLocals.map { found in
            Choice(title: found.kind.displayName, detail: found.model) {
                settings.useLocal(found.kind, model: found.model)
            }
        }
        let bots = detector.readyBots.map { recipe in
            Choice(title: recipe.name) { settings.useBot(recipe) }
        }
        return locals + bots
    }

    /// "LM Studio is open, but its server is off…" when that is why nothing was found.
    private var serverOffHint: String? {
        guard let off = detector.locals.first(where: { $0.state == .serverOff }) else { return nil }
        return off.kind == .lmStudio
            ? L10n.tr("LM Studio is open, but its server is off. Turn it on in LM Studio's Developer tab.")
            : L10n.tr("%@ is open, but its server is off. Start the server there.", off.kind.displayName)
    }
}
