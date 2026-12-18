import AppKit
import Observation
import ReaderCore

/// One "connect my AI plan" run, shown inside the Add AI Bot sheet. Drives ReaderCore's `PlanConnector`
/// (a fake in `--demo` / `--demo-helper`, so nothing is installed and nothing real changes). On success it adds
/// and uses the bot and tells the setup guide (`.aiConnected`, posted by `SettingsStore.useBot`).
@MainActor @Observable
final class ConnectSession {
    static let shared = ConnectSession()

    enum State: Equatable {
        case idle
        case running(message: String, fraction: Double?)
        /// Waiting for the user to do something outside the app (log in, get the Gemini app).
        case needsUser(message: String)
        case connected(AIPlan)
        /// `chooseAnotherWay`: from ReaderCore's `ConnectRecoveryPolicy` (unrecoverable, or failed again and again).
        case failed(message: String, chooseAnotherWay: Bool)
    }

    /// nil until the user picks (or the plan's tool was found on this Mac).
    private(set) var selectedPlan: AIPlan?
    private(set) var state: State = .idle
    /// Whether the step now running may show the Mac's own password window.
    private(set) var mayAskForPassword = false
    /// A sign-in QR code the app printed (Doubao), as monospaced text; nil when there is none.
    private(set) var signInCode: String?
    /// The Node.js installer is open and waiting for the user.
    private(set) var installerOpen = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastPlan: AIPlan?
    @ObservationIgnored private var stopToken = ConnectStopToken()
    @ObservationIgnored private var recovery = ConnectRecoveryPolicy()
    /// "Setup stopped." after a stop, until the next run or reset.
    private(set) var stoppedMessage: String?

    var isRunning: Bool {
        switch state {
        case .running, .needsUser: true
        default: false
        }
    }

    /// The user picked a plan.
    func choose(_ plan: AIPlan?) {
        guard !isRunning, plan != selectedPlan else { return }
        selectedPlan = plan
        if case .idle = state {} else { state = .idle }
        if plan != nil { HelperModel.shared.notify(.planChosen) }
    }

    /// Back to the plan list (a finished or failed run is forgotten).
    func reset() {
        guard !isRunning else { return }
        state = .idle
        stoppedMessage = nil
        signInCode = nil
    }

    func connect(_ plan: AIPlan) {
        task?.cancel()
        selectedPlan = plan
        lastPlan = plan
        mayAskForPassword = false
        stoppedMessage = nil
        signInCode = nil
        installerOpen = false
        stopToken = ConnectStopToken()
        let token = stopToken
        state = .running(message: L10n.tr("Looking at this Mac\u{2026}"), fraction: nil)
        let connector: any StoppablePlanConnecting = LaunchOptions.isDemo
            ? FakeConnector() : PlanConnector(runner: ProcessCommandRunner())
        task = Task { [weak self] in
            for await progress in connector.connect(plan, stop: token) {
                guard !Task.isCancelled, let self else { return }
                await self.apply(progress)
            }
            guard !Task.isCancelled, let self else { return }
            if self.isRunning { self.state = .failed(message: L10n.tr("It didn't finish. Try again."), chooseAnotherWay: false) }
        }
    }

    /// Asks the engine to stop. A running install finishes first (never half-installed); the engine then reports
    /// "stopped" and the sheet shows the plan list again with "Setup stopped.".
    func stop() {
        guard isRunning else { return }
        stopToken.stop()
        mayAskForPassword = false
        state = .running(message: L10n.tr("Stopping after this step\u{2026}"), fraction: nil)
    }

    func retry() {
        if let plan = lastPlan ?? selectedPlan { connect(plan) }
    }

    /// The plan's download or login page again.
    func reopenLoginPage() {
        guard let plan = selectedPlan, let url = PlanConnectDescription.make(for: plan).loginPage else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Progress

    private func apply(_ progress: ConnectProgress) async {
        let plan = progress.plan
        mayAskForPassword = progress.step.mayAskForMacPassword
        installerOpen = false
        switch progress.milestone {
        case .stopped:
            state = .idle
            stoppedMessage = L10n.tr("Setup stopped.")
            return
        case .downloadPageOpened:
            state = .needsUser(message: L10n.tr("The download page is open. Get the Gemini app there."))
            return
        case .appFound:
            state = .needsUser(message: L10n.tr("The Gemini app is here. Open it and log in with Google."))
            return
        case .systemInstallerOpened:
            installerOpen = true
            state = .needsUser(message: L10n.tr("The Node.js installer is open. Follow it, then come back."))
            return
        case .signInCode(let code):
            signInCode = code
            state = .needsUser(message: L10n.tr("Scan the code with %@.", plan.displayName))
            return
        case .loggedIn:
            state = .running(message: L10n.tr("Logged in."), fraction: nil)
            return
        case .timedOut:
            state = .running(message: L10n.tr("Still waiting\u{2026}"), fraction: nil)
            return
        case nil:
            break
        }
        switch progress.step {
        case .checking:
            state = .running(message: L10n.tr("Looking at this Mac\u{2026}"), fraction: nil)
        case .installing(let fraction):
            state = .running(message: L10n.tr("Getting it ready\u{2026}"), fraction: fraction)
        case .waitingForLogin:
            switch plan {
            case .gemini: state = .needsUser(message: L10n.tr("Get the Gemini app, open it and log in with Google."))
            case .doubao: state = .needsUser(message: L10n.tr("Starting the sign-in\u{2026}"))
            default: state = .needsUser(message: L10n.tr("Log in in your browser, then come back."))
            }
        case .testing:
            state = .running(message: L10n.tr("Checking that it works\u{2026}"), fraction: nil)
        case .ready(let recipeID):
            await finish(plan, recipeID: recipeID)
        case .failed(let failure):
            let next = recovery.record(failure, for: plan)
            state = .failed(message: Self.text(for: failure), chooseAnotherWay: next == .chooseAnotherWay)
        }
    }

    private func finish(_ plan: AIPlan, recipeID: String) async {
        if LaunchOptions.isDemo {
            // Nothing real is saved (C20); Doubao has no built-in recipe to add.
            if plan != .doubao { SettingsStore.shared.addBot(recipeID) }
            HelperModel.shared.notify(.aiConnected)
            state = .connected(plan)
            return
        }
        let store = ToolRecipeStore.shared
        await store.reload()
        if plan == .doubao { saveDoubaoRecipe(recipeID, in: store) }
        if let recipe = store.recipe(id: recipeID) {
            SettingsStore.shared.useBot(recipe) // adds it, switches to it, posts .aiConnected
            recovery.reset(plan)
            state = .connected(plan)
        } else {
            state = .failed(message: L10n.tr("It didn't finish. Try again."), chooseAnotherWay: false)
        }
    }

    /// Doubao is a catalog app, not a built-in tool: its recipe is written now that the test passed.
    private func saveDoubaoRecipe(_ id: String, in store: ToolRecipeStore) {
        guard let entry = AIAppCatalog.entry(id: id), let program = AIAppSetUp.locateProgram(entry) else { return }
        try? store.save(AIAppSetUp.recipe(for: entry, program: program))
    }

    private static func text(for failure: ConnectFailure) -> String {
        switch failure {
        case .planNotSupported: L10n.tr("This plan can't be connected from here yet.")
        case .installFailed: L10n.tr("Getting it ready didn't work.")
        case .installCancelled: L10n.tr("The password window was closed.")
        case .loginNotFinished: L10n.tr("The login wasn't finished.")
        case .testFailed: L10n.tr("It didn't answer. Check your plan.")
        case .noInternet: L10n.tr("No internet connection.")
        case .notEnoughDisk(let gb): L10n.tr("Not enough free space. Free about %d GB.", gb)
        }
    }
}

/// `--demo` / `--demo-helper`: walks through the steps with fake timing. Installs and changes nothing.
private nonisolated struct FakeConnector: StoppablePlanConnecting {
    func connect(_ plan: AIPlan) -> AsyncStream<ConnectProgress> { connect(plan, stop: ConnectStopToken()) }

    func connect(_ plan: AIPlan, stop: ConnectStopToken) -> AsyncStream<ConnectProgress> {
        AsyncStream { continuation in
            let task = Task {
                guard plan != .grok else {
                    continuation.yield(ConnectProgress(plan: plan, step: .failed(.planNotSupported)))
                    continuation.finish()
                    return
                }
                let recipeID = plan.tool?.recipeID ?? "doubao-cli"
                let steps: [ConnectStep] = [.checking, .installing(fraction: 0.3), .installing(fraction: 0.8),
                                            .waitingForLogin, .testing, .ready(recipeID: recipeID)]
                for step in steps {
                    try? await Task.sleep(for: .seconds(1.2))
                    if Task.isCancelled { break }
                    if stop.isRequested {
                        continuation.yield(ConnectProgress(plan: plan, step: .failed(.installCancelled), milestone: .stopped))
                        break
                    }
                    continuation.yield(ConnectProgress(plan: plan, step: step))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
