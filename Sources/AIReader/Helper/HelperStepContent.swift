import ReaderCore
import SwiftUI

// Plain words: at most 12 words a sentence, no computer terms, say what happens next.

/// The helper's own content inside the guide label. Setup now happens on the real Settings page, so only two
/// stops carry content: Welcome (the Start button) and the connect stop (the "no AI yet" confirm).
struct HelperStepContentView: View {
    let model: HelperModel
    let content: HelperStopContent

    var body: some View {
        switch content {
        case .recommendation: StartContent(model: model)
        case .connecting: StopConfirmContent(model: model)
        case .none: EmptyView()
        }
    }
}

/// "Set up AI" link next to Open Settings… in the sidebar's no-model line.
struct SetUpAILink: View {
    var body: some View {
        Button(L10n.tr("Set up AI")) { HelperModel.shared.startSetUpAI() }
            .quietAction()
    }
}

/// Welcome: the one primary button.
private struct StartContent: View {
    let model: HelperModel

    var body: some View {
        Button(L10n.tr("Start")) { model.beginSettingsSteps() }.buttonStyle(.primaryAction)
    }
}

/// Shown only after "Stop setup" during a running connect.
private struct StopConfirmContent: View {
    let model: HelperModel

    var body: some View {
        if model.confirmingStop {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("You'll have no AI yet.")).font(.system(size: 13)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button(L10n.tr("Stop setup")) { model.stopSetupConfirmed() }.quietAction()
                    Spacer(minLength: 0)
                    Button(L10n.tr("Keep going")) { model.keepGoing() }.buttonStyle(.primaryAction)
                }
            }
        }
    }
}
