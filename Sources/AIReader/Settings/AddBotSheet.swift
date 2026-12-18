import AppKit
import ReaderCore
import SwiftUI

/// "Add AI Bot": one page, no Advanced (owner decision 2026-12-11). Top to bottom:
///  1. every AI app found on this Mac, each with Use;
///  2. "Which AI app do you use?" + Connect — a known app is installed and signed in;
///  3. any other name: the button says Set Up and `AIAppCatalog` picks the one way that fits (v0.4): a known
///     command-line app is found, signed in by Glossar when it needs an account, and tested; an app that isn't
///     installed gets its official install page; an API-only service goes to API settings; an unknown name is found
///     by looking for a program of that name and trying the usual one-shot ways.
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

    @ViewBuilder
    private var middle: some View {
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
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Add AI Bot")).font(.title3.weight(.semibold))
            // The middle scrolls when it grows (a QR code, long messages); Cancel / Done always stay visible.
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { middle }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setUp.returnFromGuide()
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
                .helperAnchor(.addBotPlanList)
            if matchedPlan == .gemini {
                Text(L10n.tr("Get the Gemini app, open it and log in with Google."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("Open the download page")) { openLoginPage(.gemini) }.quietAction()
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
            session.choose(plan)
            session.connect(plan)
        } else {
            setUp.start(name: trimmedName)
        }
    }

    /// The one prominent action; dimmed (not restyled) until something is typed.
    private var connectButton: some View {
        Button(matchedPlan == nil && hasText ? L10n.tr("Set Up") : L10n.tr("Connect"), action: connectTyped)
            .buttonStyle(.primaryAction)
            .disabled(!hasText)
            .helperAnchor(.addBotConnect)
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
        .helperAnchor(.addBotConnect)
    }

    private func waitingBlock(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let code = session.signInCode {
                Text(code)
                    .font(.system(size: 6, design: .monospaced))
                    .lineSpacing(0)
                    .fixedSize()
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(.black)
            }
            HStack {
                if session.selectedPlan != .doubao {
                    Button(session.selectedPlan == .gemini ? L10n.tr("Open the download page")
                           : L10n.tr("Open the login page again")) { session.reopenLoginPage() }
                        .quietAction()
                }
                Spacer()
                Button(L10n.tr("Stop")) { session.stop() }.quietAction()
            }
        }
        .helperAnchor(.addBotConnect)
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
        .helperAnchor(.addBotConnect)
    }

    private func openLoginPage(_ plan: AIPlan) {
        if let url = PlanConnectDescription.make(for: plan).loginPage { openURL(url) }
    }

    /// Use on a bot Set Up just found: saved and approved now (not before), under an id no other bot has.
    private func useNewBot(_ found: ToolRecipe) {
        var recipe = found
        let store = ToolRecipeStore.shared
        // Never overwrite another bot: give this one a free id ("grok", "grok-2", …).
        let base = recipe.id
        var n = 2
        // The same app set up again replaces its own recipe (same id and name); another bot is never overwritten.
        while let existing = store.recipe(id: recipe.id), existing.name != recipe.name { recipe.id = "\(base)-\(n)"; n += 1 }
        do { try store.save(recipe) } catch {
            saveProblem = L10n.tr("Glossar couldn't save it. Click Set Up to try again.")
            return
        }
        onEnabled(recipe)
        dismiss()
    }

    /// What the guide should talk about (U32).
    private var guideState: AddBotGuideState {
        // Connect (a known plan) signing in: the app's own sign-in is open.
        if case .needsUser = session.state, let plan = session.selectedPlan, plan != .gemini { return .signingIn(plan.displayName) }
        switch setUp.phase {
        case .looking(let name), .trying(let name): return .settingUp(name)
        case .works(let recipe): return .works(recipe.name)
        case .noWay(let name), .couldntReach(let name): return .noWay(name)
        case .installCLI(let name, _): return .installCLI(name)
        case .apiOnly(let name, _): return .apiOnly(name)
        case .signingIn(let name, _): return .signingIn(name)
        case .idle:
            guard hasText else { return .none }
            return matchedPlan == nil ? .typedNew(trimmedName) : .typedKnown(trimmedName)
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
            case .signingIn(let name, let code):
                signingInBlock(name: name, code: code)
            case .works(let recipe):
                ActionBlock(message: L10n.tr("%@ works.", recipe.name), systemImage: "checkmark.circle") {
                    Button(L10n.tr("Use")) { useNewBot(recipe) }.buttonStyle(.primaryAction)
                        .helperAnchor(.addBotConnect)
                }
            case .installCLI(_, let url):
                ActionBlock(message: L10n.tr("Install its command-line version.")) {
                    Button(L10n.tr("Open official guide")) {
                        setUp.openedGuide()
                        if let url { openURL(url) }
                    }
                    .buttonStyle(.primaryAction)
                    .helperAnchor(.addBotOfficialGuide)
                }
                changeNameButton
            case .apiOnly(_, let address):
                ActionBlock(message: L10n.tr("This one works with an API key.")) {
                    Button(L10n.tr("Open API settings")) {
                        settings.openAPI(prefilledBaseURL: address)
                        dismiss()
                    }
                    .buttonStyle(.primaryAction)
                    .helperAnchor(.addBotOpenAPI)
                }
                changeNameButton
            case .couldntReach(let name):
                Label(ReaderError.toolCouldntReachServer(name).localizedMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L10n.tr("Try Again")) { setUp.start(name: name) }.buttonStyle(.primaryAction)
                        .helperAnchor(.addBotConnect)
                    Spacer()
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

extension AddBotSheet {
    /// Back to the name box with the name kept (a typo in the name must not trap the user).
    fileprivate var changeNameButton: some View {
        HStack { Button(L10n.tr("Change name")) { setUp.stop() }.quietAction(); Spacer() }
    }

    fileprivate func signingInBlock(name: String, code: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(code == nil ? L10n.tr("Sign in on the page that opened.") : L10n.tr("Scan the code with %@.", name))
                    .font(.callout)
            }
            if let code {
                Text(code)
                    .font(.system(size: 6, design: .monospaced))
                    .lineSpacing(0)
                    .fixedSize()
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .foregroundStyle(.black)
            }
            HStack { Button(L10n.tr("Stop")) { setUp.stop() }.quietAction().helperAnchor(.addBotConnect); Spacer() }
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
        /// A dropped connection (VPN, proxy): the plain "couldn't reach its server" line and Try Again.
        case couldntReach(String)
        /// "Install its command-line version." [Open official guide]: the app and the page to open.
        case installCLI(String, URL?)
        /// "This one works with an API key." [Open API settings]: the service and its server address.
        case apiOnly(String, URL?)
        /// Glossar started the app's own sign-in; `code` is the QR code it printed.
        case signingIn(String, code: String?)
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The official guide was opened: back in Glossar the card gives way to "Click Set Up.".
    @ObservationIgnored private var guideOpened = false

    var isIdle: Bool { phase == .idle }
    var isTrying: Bool { if case .trying = phase { true } else { false } }

    func openedGuide() { guideOpened = true }

    /// The user came back from the install page.
    func returnFromGuide() {
        guard guideOpened else { return }
        guideOpened = false
        if case .installCLI = phase { phase = .idle }
    }

    func start(name: String) {
        task?.cancel()
        guideOpened = false
        switch AIAppSetUp.route(for: name) {
        case .apiOnly(let entry):
            phase = .apiOnly(entry.displayName, entry.apiBaseURL)
        case .cli(let entry):
            phase = .looking(entry.displayName)
            task = Task { [weak self] in
                if LaunchOptions.isDemo { await self?.demo(entry.displayName) } else { await self?.live(entry) }
            }
        case .unknown(let typed):
            phase = .looking(typed)
            task = Task { [weak self] in
                if LaunchOptions.isDemo { await self?.demo(typed) } else { await self?.liveUnknown(typed) }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        guideOpened = false
        phase = .idle
    }

    /// A known command-line app: found, signed in by Glossar when it needs an account, tested.
    private func live(_ entry: AIAppEntry) async {
        let name = entry.displayName
        let outcome = await AIAppSetUp.run(
            entry: entry, runner: ProcessCommandRunner(),
            progress: { [weak self] progress in
                Task { @MainActor in
                    switch progress {
                    case .testing: self?.phase = .trying(name)
                    case .signingIn(let code): self?.phase = .signingIn(name, code: code)
                    }
                }
            },
            test: AIAppSetUp.liveTest())
        guard !Task.isCancelled else { return }
        switch outcome {
        case .works(let recipe):
            phase = .works(recipe) // saved (and approved) only when the user clicks Use
        case .notInstalled:
            phase = .installCLI(name, AIAppSetUp.guideURL(for: .cli(entry)))
        case .noWay(let error):
            if case .toolCouldntReachServer = error { phase = .couldntReach(name) } else { phase = .noWay(name) }
        }
    }

    /// A name Glossar doesn't know: look for a program of that name and try the usual one-shot ways.
    private func liveUnknown(_ name: String) async {
        let outcome = await NewBotProbe.run(
            name: name,
            didFind: { await MainActor.run { [weak self] in
                if let self, case .looking = self.phase { self.phase = .trying(name) }
            } },
            runner: NewBotProbe.liveRunner())
        guard !Task.isCancelled else { return }
        switch outcome {
        case .notFound:
            phase = .installCLI(name, AIAppSetUp.guideURL(for: .unknown(name)))
        case .noWay:
            phase = .noWay(name)
        case .works(let recipe):
            phase = .works(recipe)
        }
    }

    /// A demo run never starts, signs in or saves anything real (C20): a short fake "works".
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

/// Recognises what the user typed through `AIAppCatalog` (case, spaces and punctuation ignored). Only the apps with a
/// one-click Connect give a plan; anything else is set up by `AIAppSetUp`.
enum PlanNameMatcher {
    static func plan(for typed: String) -> AIPlan? {
        switch AIAppCatalog.match(typed)?.id {
        case "codex": .chatGPT
        case "claude-code": .claude
        case "antigravity": .gemini
        case "doubao-cli": .doubao
        default: nil
        }
    }
}
