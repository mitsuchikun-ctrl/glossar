import ReaderCore
import SwiftUI

// The buttons some cards carry themselves. One coloured button per card (D23).

/// What the guide label shows under a card's line, picked by the card.
struct HelperStepContentView: View {
    let model: HelperModel
    let stop: HelperStop

    var body: some View {
        switch stop.id {
        case "welcome": WelcomeButtons(model: model)
        case "choose": ChooseButtons(model: model)
        case "local.check": LocalCheckButtons(model: model)
        case "offer": OfferButtons(model: model)
        default:
            if stop.content == .connecting { StopConfirmContent(model: model) }
        }
    }
}

/// "Set up AI" button next to Open Settings… in the sidebar's no-model line.
struct SetUpAILink: View {
    var body: some View {
        Button(L10n.tr("Set up AI")) { HelperModel.shared.startSetUpAI() }
            .quietAction()
    }
}

/// Welcome: the one coloured button is [Use <app>] when an AI app was found, else [Start]; Other ways… and Not now
/// are small and grey. Too narrow for one row: the coloured button goes on top.
private struct WelcomeButtons: View {
    let model: HelperModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                quiet
                Spacer(minLength: 0)
                primary
            }
            VStack(alignment: .leading, spacing: 8) {
                primary
                HStack(spacing: 8) { quiet }
            }
        }
    }

    @ViewBuilder
    private var quiet: some View {
        Button(L10n.tr("Not now")) { model.skip() }.quietAction()
        Button(L10n.tr("Other ways\u{2026}")) { model.showOtherWays() }.quietAction()
    }

    @ViewBuilder
    private var primary: some View {
        if let name = model.foundBotName {
            Button(L10n.tr("Use %@", name)) { model.useFoundBot() }.buttonStyle(.primaryAction)
        } else {
            Button(L10n.tr("Start")) { model.startWithBot() }.buttonStyle(.primaryAction)
        }
    }
}

/// "Choose a way." [API key] [On this Mac]. Local model is offered, not recommended: it stays the small button.
private struct ChooseButtons: View {
    let model: HelperModel

    var body: some View {
        HStack(spacing: 8) {
            Button(L10n.tr("API key")) { model.chooseAPIKey() }.buttonStyle(.primaryAction)
            Button(L10n.tr("On this Mac")) { model.chooseLocal() }.quietAction()
        }
    }
}

/// The Mac check card: [AI app] when this Mac is too slow, else Next.
private struct LocalCheckButtons: View {
    let model: HelperModel

    var body: some View {
        if let advice = model.detection?.advice {
            HStack {
                Spacer(minLength: 0)
                if advice.tier == .tooSlow {
                    Button(L10n.tr("AI app")) { model.useAIAppInstead() }.buttonStyle(.primaryAction)
                } else {
                    Button(L10n.tr("Next")) { model.next() }.buttonStyle(.primaryAction)
                }
            }
        }
    }
}

/// End of the User Guide: "See more?" [Show me] · Later.
private struct OfferButtons: View {
    let model: HelperModel

    var body: some View {
        HStack(spacing: 8) {
            Button(L10n.tr("Later")) { model.finish() }.quietAction()
            Spacer(minLength: 0)
            Button(L10n.tr("Show me")) { model.showMore() }.buttonStyle(.primaryAction)
        }
    }
}

/// Shown only after "Stop setup" during a running connect.
private struct StopConfirmContent: View {
    let model: HelperModel

    var body: some View {
        if model.confirmingStop {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("You'll have no AI yet.")).font(.system(size: 13)).foregroundStyle(Color.primary.opacity(0.75))
                HStack(spacing: 12) {
                    Button(L10n.tr("Stop setup")) { model.stopSetupConfirmed() }.quietAction()
                    Spacer(minLength: 0)
                    Button(L10n.tr("Keep going")) { model.keepGoing() }.buttonStyle(.primaryAction)
                }
            }
        }
    }
}
