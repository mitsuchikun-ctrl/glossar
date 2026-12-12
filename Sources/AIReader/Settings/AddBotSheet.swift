import AppKit
import ReaderCore
import SwiftUI

/// "Add AI Bot": one page, no Advanced (owner decision 2026-12-11). Top to bottom:
///  1. every AI app found on this Mac, each with Use;
///  2. "Which AI app do you use?" + Connect — a known app is installed and signed in;
///  3. an app Glossar doesn't know by name: the button says Set Up; Glossar looks for a program of that name on
///     this Mac, tries the usual one-shot ways to ask it, and offers Use when one answers (Stage 8).
/// Nothing is used until the user clicks.
struct AddBotSheet: View {
    /// Called with the recipe the user enabled (the caller then selects it).
    var onEnabled: (ToolRecipe) -> Void = { _ in }

    @State private var store = ToolRecipeStore.shared
    @State private var setUp = NewBotSetUp()
    @State private var saveProblem: String?
    @State private var detector = ConnectionDetector.shared
    @State private var settings = SettingsStore.shared
    @State private var session = ConnectSession.shared
    /// What the user typed for "Which AI app do you use?" (or a pasted recipe).
    @State private var typedName = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Add AI Bot")).font(.title3.weight(.semibold))
            foundSection
            switch session.state {
            case .idle:
                if setUp.isIdle { nameField } else { setUpBlock }
            case .running(let message, let fraction):
                progressBlock(message: message, fraction: fraction)
            case .needsUser(let message):
                waitingBlock(message: message)
            case .connected(let plan):
                connectedBlock(plan)
            case .failed(let message, let another):
                failedBlock(message: message, chooseAnotherWay: another)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if case .connected = session.state {
                    Button(L10n.tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460, alignment: .topLeading)
        .frame(minHeight: 280, alignment: .topLeading)
        .task { await detector.refresh() }
        .task { await store.reload() }
        .onAppear {
            session.reset()
            HelperModel.shared.notify(.addBotOpened)
        }
        .onChange(of: guideState, initial: true) { _, state in HelperModel.shared.addBotState = state }
        .onDisappear {
            if session.isRunning { session.stop() }
            setUp.stop()
            BotTester.shared.cancelAll()
            HelperModel.shared.addBotState = .none
            HelperModel.shared.notify(.addBotClosed)
        }
    }

    /// Built-in bots that are installed and signed in but not added yet.
    static func suggestions(detector: ConnectionDetector, settings: SettingsStore) -> [ToolRecipe] {
        detector.readyBots.filter { $0.source == .builtIn && !settings.addedBotIDs.contains($0.id) }
    }

    private var suggestions: [ToolRecipe] { Self.suggestions(detector: detector, settings: settings) }

    // MARK: 1. Found on this Mac

    @ViewBuilder
    private var foundSection: some View {
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Found on this Mac")).font(.caption).foregroundStyle(.secondary)
                ForEach(suggestions) { found in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(found.name).font(.callout)
                            Spacer()
                            BotTestControl(recipe: found)
                            Button(L10n.tr("Use")) { onEnabled(found); dismiss() }.quietAction()
                        }
                        BotTestResult(recipeID: found.id)
                    }
                }
            }
            .helperAnchor(.addBotFound)
            Divider()
        }
    }

    // MARK: 2. Which AI app do you use?

    private var matchedPlan: AIPlan? { PlanNameMatcher.plan(for: typedName) }
    private var trimmedName: String { typedName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasText: Bool { !trimmedName.isEmpty }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Which AI app do you use?")).font(.callout.weight(.medium))
            TextField(L10n.tr("Which AI app do you use?"), text: $typedName, prompt: Text(L10n.tr("Type its name")))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit(connectTyped)
                .onChange(of: typedName) { setUp.clearMessage() }
                .helperAnchor(.addBotPlanList)
            if matchedPlan == .gemini {
                Text(L10n.tr("Get the Gemini app, open it and log in with Google."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("Open the download page")) { openLoginPage(.gemini) }.quietAction()
            }
            if let message = setUp.message {
                Text(message).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = session.stoppedMessage {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if let plan = matchedPlan, PlanConnectDescription.make(for: plan).mayAskForMacPassword {
                Text(L10n.tr("Your Mac may ask for its password."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                connectButton
            }
        }
    }

    private func connectTyped() {
        guard hasText else { return }
        if let plan = matchedPlan {
            setUp.clearMessage()
            session.choose(plan)
            session.connect(plan)
        } else {
            setUp.start(name: trimmedName)
        }
    }

    /// Plain secondary until something is typed, then the one prominent action.
    @ViewBuilder
    private var connectButton: some View {
        if hasText {
            Button(matchedPlan == nil ? L10n.tr("Set Up") : L10n.tr("Connect"), action: connectTyped)
                .buttonStyle(.primaryAction)
                .helperAnchor(.addBotConnect)
        } else {
            Button(L10n.tr("Connect")) {}
                .buttonStyle(.bordered)
                .disabled(true)
                .helperAnchor(.addBotConnect)
        }
    }

    private func progressBlock(message: String, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let fraction { ProgressView(value: fraction) } else { ProgressView().controlSize(.small) }
            Text(message).font(.callout)
            if session.mayAskForPassword {
                Text(L10n.tr("Your Mac may ask for its password.")).font(.caption).foregroundStyle(.secondary)
            }
            Button(L10n.tr("Stop")) { session.stop() }.quietAction()
        }
    }

    private func waitingBlock(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(session.selectedPlan == .gemini ? L10n.tr("Open the download page")
                       : L10n.tr("Open the login page again")) { session.reopenLoginPage() }
                    .quietAction()
                Spacer()
                Button(L10n.tr("Stop")) { session.stop() }.quietAction()
            }
        }
    }

    private func connectedBlock(_ plan: AIPlan) -> some View {
        Label(L10n.tr("%@ is connected.", plan.displayName), systemImage: "checkmark.circle")
            .font(.callout)
    }

    private func failedBlock(message: String, chooseAnotherWay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.tr("Try Again")) { session.retry() }.buttonStyle(.primaryAction)
                if chooseAnotherWay {
                    // Back to naming an app; an unknown one is set up by Glossar itself.
                    Button(L10n.tr("Choose another way")) {
                        session.reset()
                        typedName = ""
                    }.quietAction()
                }
            }
        }
    }

    private func openLoginPage(_ plan: AIPlan) {
        if let url = PlanConnectDescription.make(for: plan).loginPage { openURL(url) }
    }

    /// Use on a bot Set Up just found: saved and approved now (not before), under an id no other bot has.
    private func useNewBot(_ found: ToolRecipe) {
        var recipe = found
        if !LaunchOptions.isDemo {
            let store = ToolRecipeStore.shared
            // Never overwrite another bot: give this one a free id ("grok", "grok-2", …).
            let base = recipe.id
            var n = 2
            while store.recipe(id: recipe.id) != nil { recipe.id = "\(base)-\(n)"; n += 1 }
            do { try store.save(recipe) } catch {
                saveProblem = L10n.tr("Glossar couldn't save it. Click Set Up to try again.")
                return
            }
        }
        onEnabled(recipe)
        dismiss()
    }

    /// What the guide should talk about (U32).
    private var guideState: AddBotGuideState {
        switch setUp.phase {
        case .looking(let name), .trying(let name): return .settingUp(name)
        case .works(let recipe): return .works(recipe.name)
        case .noWay(let name): return .noWay(name)
        case .idle: return hasText && matchedPlan == nil ? .typedNew(trimmedName) : .none
        }
    }

    // MARK: 3. Set Up an app Glossar doesn't know

    @ViewBuilder
    private var setUpBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let saveProblem { Text(saveProblem).font(.caption).foregroundStyle(.orange) }
            switch setUp.phase {
            case .looking(let name), .trying(let name):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(setUp.isTrying ? L10n.tr("Trying %@…", name) : L10n.tr("Looking for %@ on this Mac…", name))
                        .font(.callout)
                }
                HStack { Button(L10n.tr("Stop")) { setUp.stop() }.quietAction().helperAnchor(.addBotConnect); Spacer() }
            case .works(let recipe):
                ActionBlock(message: L10n.tr("%@ works.", recipe.name), systemImage: "checkmark.circle") {
                    Button(L10n.tr("Use")) { useNewBot(recipe) }.buttonStyle(.primaryAction)
                        .helperAnchor(.addBotConnect)
                }
            case .noWay(let name):
                Label(L10n.tr("%@ is on this Mac, but Glossar couldn't talk to it.", name),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L10n.tr("Try Again")) { setUp.start(name: name) }.buttonStyle(.primaryAction)
                        .helperAnchor(.addBotConnect)
                    Spacer()
                }
            case .idle:
                EmptyView()
            }
        }
    }
}

// MARK: - Set Up run

/// One "Set Up" run for an app Glossar doesn't know: finds its program, tries the usual ways (`NewBotProbe`), saves
/// the one that works as an approved custom recipe. In --demo nothing real runs and nothing is saved (C20).
@MainActor @Observable
final class NewBotSetUp {
    enum Phase: Equatable {
        case idle, looking(String), trying(String), works(ToolRecipe), noWay(String)
    }

    private(set) var phase: Phase = .idle
    /// Shown under the name field: "Install X first…" or the save problem.
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isIdle: Bool { phase == .idle }
    var isTrying: Bool { if case .trying = phase { true } else { false } }

    func clearMessage() { message = nil }

    func start(name: String) {
        task?.cancel()
        message = nil
        phase = .looking(name)
        task = Task { [weak self] in
            if LaunchOptions.isDemo { await self?.demo(name) } else { await self?.live(name) }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if case .looking = phase { phase = .idle } else if case .trying = phase { phase = .idle }
    }

    private func live(_ name: String) async {
        let outcome = await NewBotProbe.run(
            name: name,
            didFind: { await MainActor.run { [weak self] in
                if let self, case .looking = self.phase { self.phase = .trying(name) }
            } },
            runner: NewBotProbe.liveRunner())
        guard !Task.isCancelled else { return }
        switch outcome {
        case .notFound:
            message = L10n.tr("Install %@ first, then click Set Up again.", name)
            phase = .idle
        case .noWay:
            phase = .noWay(name)
        case .works(let recipe):
            phase = .works(recipe)   // saved (and approved) only when the user clicks Use
        }
    }

    private func demo(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        phase = .trying(name)
        try? await Task.sleep(for: .milliseconds(900))
        guard !Task.isCancelled else { return }
        phase = .works(ToolRecipe(id: RecipeValidation.makeID(from: name), name: name, program: "/opt/homebrew/bin/demo",
                                  arguments: ["-p", "{prompt}"], enabled: true, source: .manual))
    }
}

// MARK: - Typed app name → plan

/// Recognises what the user typed (case, spaces and punctuation ignored). Anything else is not a known app.
enum PlanNameMatcher {
    static func plan(for typed: String) -> AIPlan? {
        let key = String(typed.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        switch key {
        case "chatgpt", "openai", "codex": return .chatGPT
        case "claude", "claudecode", "anthropic": return .claude
        case "gemini", "google", "antigravity", "agy": return .gemini
        default: return nil
        }
    }
}
