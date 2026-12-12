import AppKit
import Foundation
import Observation
import ReaderCore

// OWNER: Stage 7 Worker B (Helper flow). Contract: specs/stage7-round1.md. The guide layer reads this model
// (stops, currentIndex, position, next/back/skip); Step-0 hooks in ReaderWindow / SettingsView call it.

/// The two guides of the helper. Each starts on its own and is remembered separately.
enum HelperGuide: Hashable, Sendable {
    /// Welcome, then the real Settings page, then "Your AI is ready." (no counter).
    case setUpAI
    /// Select words, sidebar, ask field, box, "You're ready." (counts "n of m").
    case readingTour
}

/// The helper: one guide at a time, shown on the front Glossar window. Setup points at the real Settings
/// controls; connecting itself is done by `ConnectSession` (the Add AI Bot sheet). Nothing is installed or
/// switched without a click.
@MainActor @Observable
final class HelperModel {
    /// Set by the Add AI Bot window (AddBotSheet) so the guide follows Set Up.
    var addBotState: AddBotGuideState = .none
    static let shared = HelperModel()

    /// UserDefaults keys: true once that guide was skipped or finished.
    static let finishedKey = "setupHelperFinished"
    static let tourFinishedKey = "readingTourFinished"

    /// The way picked on the "Connect with" control.
    private enum Branch: Hashable { case bot, local, key }

    /// What was found on this Mac (cheap, local only).
    struct Detection: Equatable {
        var local: ConnectionDetector.LocalFinding?
        var botName: String?
        var lmStudioInstalled: Bool
        var advice: LocalModelAdvice
    }

    private(set) var stops: [HelperStop] = []
    private(set) var currentIndex = 0
    private(set) var isRunning = false
    private(set) var guide: HelperGuide = .setUpAI
    private(set) var reason: HelperStartReason = .firstLaunch
    private(set) var detection: Detection?
    /// True after "Stop setup" was pressed during a running connect; the label asks once.
    private(set) var confirmingStop = false
    /// Under `--demo-helper` nothing real is switched; this is the run's own "AI is set up".
    private(set) var connectedInDemo = false

    @ObservationIgnored private var branch: Branch?
    @ObservationIgnored private var branchTask: Task<Void, Never>?
    @ObservationIgnored private var isDetecting = false
    @ObservationIgnored private var autoStartChecked = false
    @ObservationIgnored private var chainTourAfterSetup = false

    /// The current stop, with titles that follow what is happening (found bot, connect progress, Mac check).
    var currentStop: HelperStop? {
        guard isRunning, stops.indices.contains(currentIndex) else { return nil }
        return resolved(stops[currentIndex])
    }

    /// 1-based position and count of the stops.
    var position: (index: Int, count: Int) { (currentIndex + 1, stops.count) }
    var canGoBack: Bool { isRunning && currentIndex > 0 }

    /// Title of the label's secondary button.
    var skipTitle: String {
        if connectIsRunning { return L10n.tr("Stop setup") }
        return guide == .setUpAI ? L10n.tr("Skip setup") : L10n.tr("Skip tour")
    }

    /// Title of the label's primary button on the last stop.
    var lastButtonTitle: String {
        currentStop?.id == "done" ? L10n.tr("Continue") : L10n.tr("Done")
    }

    /// Setup finished or skipped before. Under `--demo-helper` always false and never written.
    var hasFinished: Bool {
        LaunchOptions.demoHelper ? false : UserDefaults.standard.bool(forKey: Self.finishedKey)
    }

    var tourHasFinished: Bool {
        LaunchOptions.demoHelper ? false : UserDefaults.standard.bool(forKey: Self.tourFinishedKey)
    }

    /// First launch may start the helper: never in `--demo` unless `--demo-helper`.
    static var autoStartAllowed: Bool { !LaunchOptions.isDemo || LaunchOptions.demoHelper }

    /// Whether an AI is ready to answer. `isConfigured` is true in every `--demo`, so `--demo-helper` ignores it.
    var aiIsSetUp: Bool {
        LaunchOptions.demoHelper ? connectedInDemo : SettingsStore.shared.isConfigured
    }

    private var connectIsRunning: Bool { ConnectSession.shared.isRunning }

    // MARK: Start and stop

    /// Step-0 hook (ReaderWindow): a document finished loading. First launch, once:
    /// no AI yet → Set up AI, then the reading tour; AI works → the reading tour only.
    func documentDidOpen() {
        guard Self.autoStartAllowed, !autoStartChecked else { return }
        autoStartChecked = true
        guard !isRunning else { return }
        if LaunchOptions.demoHelper {
            chainTourAfterSetup = true
            start(.setUpAI, reason: .firstLaunch)
            return
        }
        migrateOldFinishedFlag()
        if aiIsSetUp, !hasFinished { markSetupFinished() }
        if !aiIsSetUp, !hasFinished {
            chainTourAfterSetup = true
            start(.setUpAI, reason: .firstLaunch)
        } else if !tourHasFinished {
            start(.readingTour, reason: .firstLaunch)
        }
    }

    /// Someone who skipped or finished the one old helper has seen the tour part of it too.
    private func migrateOldFinishedFlag() {
        let d = UserDefaults.standard
        if d.bool(forKey: Self.finishedKey), d.object(forKey: Self.tourFinishedKey) == nil {
            d.set(true, forKey: Self.tourFinishedKey)
        }
    }

    func startSetUpAI() { start(.setUpAI, reason: .settingsSetUpAI) }
    func startReadingTour() {
        // The tour points at the page: get Settings out of the way first (only Settings, never a document).
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }?
            .performClose(nil)
        start(.readingTour, reason: .settingsStartAgain)
    }

    func start(_ guide: HelperGuide, reason: HelperStartReason) {
        // A demo never starts a guide BY ITSELF (documentDidOpen checks autoStartAllowed), but the restart buttons
        // always work: an explicit click must never do nothing (owner bug report 2026-12-12).
        if reason == .firstLaunch, !Self.autoStartAllowed { return }
        branchTask?.cancel()
        branch = nil
        confirmingStop = false
        if guide == .readingTour { chainTourAfterSetup = false }
        self.guide = guide
        self.reason = reason
        switch guide {
        case .setUpAI:
            stops = setupHead()
            currentIndex = 0
        case .readingTour:
            stops = tourStops()
            currentIndex = firstShownIndex(from: 0) ?? 0
        }
        isRunning = true
        entered()
        Task { await refreshDetection() }
    }

    func next() {
        guard isRunning else { return }
        guard let i = firstShownIndex(from: currentIndex + 1) else {
            finish()
            return
        }
        go(to: i)
    }

    func back() {
        guard canGoBack else { return }
        confirmingStop = false
        go(to: currentIndex - 1)
    }

    /// The label's secondary button. During a running connect it first asks once ("You'll have no AI yet.").
    func skip() {
        if connectIsRunning {
            if currentStop?.content == .connecting, !confirmingStop {
                confirmingStop = true
                return
            }
            ConnectSession.shared.stop()
        }
        finish()
    }

    func keepGoing() { confirmingStop = false }

    func stopSetupConfirmed() {
        ConnectSession.shared.stop()
        finish()
    }

    /// The label's primary button on the last stop: Continue (closes Settings) or Done.
    func pressLast() {
        if currentStop?.id == "done" {
            Self.closeSettingsWindow()
            advanceFromDone()
        } else {
            finish()
        }
    }

    /// Ends the running guide and marks it finished. Finishing setup starts the tour when this was first launch.
    func finish() {
        let ended = guide
        isRunning = false
        confirmingStop = false
        branchTask?.cancel()
        switch ended {
        case .setUpAI:
            markSetupFinished()
            if chainTourAfterSetup {
                chainTourAfterSetup = false
                if !tourHasFinished { start(.readingTour, reason: .firstLaunch) }
            }
        case .readingTour:
            markTourFinished()
        }
    }

    private func markSetupFinished() {
        if !LaunchOptions.isDemo { UserDefaults.standard.set(true, forKey: Self.finishedKey) }
    }

    private func markTourFinished() {
        if !LaunchOptions.isDemo { UserDefaults.standard.set(true, forKey: Self.tourFinishedKey) }
    }

    // MARK: Events

    /// Hooks in ReaderWindow, Settings and the Add AI Bot sheet call this.
    func notify(_ event: HelperEvent) {
        if event == .aiConnected, LaunchOptions.demoHelper { connectedInDemo = true }
        guard isRunning, let stop = currentStop else { return }
        guard guide == .setUpAI else {
            if stop.advancesOn == event { next() }
            return
        }
        let id = stop.id
        switch event {
        case .aiConnected:
            if id != "welcome", id != "done" { goToDone() }
        case .connectChoiceShown:
            if id == "choose" || Self.branchIDs.contains(id) { resolveBranch() }
        case .addBotOpened:
            if id == "bot.add" { next() }
        case .planChosen:
            if id == "bot.pick" { next() }
        case .addBotClosed:
            // Closed without a working AI (Cancel): point at Add AI Bot again, never at a control that's gone.
            if id == "bot.pick" || id == "bot.connect", let i = stops.firstIndex(where: { $0.id == "bot.add" }) {
                go(to: i)
            }
        case .settingsClosed:
            if id == "done" { advanceFromDone() } else if id != "welcome" { go(to: 0) }
        default:
            break
        }
    }

    private static let branchIDs: Set<String> = ["bot.add", "bot.pick", "bot.connect", "local.check", "local.get",
                                                  "local.model", "key"]

    private func advanceFromDone() {
        guard isRunning, currentStop?.id == "done" else { return }
        next()
    }

    private func goToDone() {
        stops = Array(stops.prefix(currentIndex + 1)) + [doneStop()]
        go(to: currentIndex + 1)
    }

    /// Settings already shows the way the guide would ask for (e.g. "Click Local model." with Local model selected):
    /// clicking it again fires nothing, so go straight on instead of waiting (UX review 2026-12-11).
    private func skipChooseIfAlreadyChosen() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))   // let Settings appear and report its controls
            guard let self, self.isRunning, self.currentStop?.id == "choose" else { return }
            let registry = HelperAnchorRegistry.shared
            let localShown = registry.frame(for: .settingsLocalCheck) != nil || registry.frame(for: .settingsLocalModel) != nil
                || registry.frame(for: .settingsGetLMStudio) != nil
            let botShown = registry.frame(for: .settingsAddAIBot) != nil
            if (self.recommendsLocal && localShown) || (!self.recommendsLocal && botShown) { self.resolveBranch() }
        }
    }

    /// Which way the user picked is read from the Settings controls that are on screen now.
    private func resolveBranch() {
        branchTask?.cancel()
        branchTask = Task { [weak self] in
            let registry = HelperAnchorRegistry.shared
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                let found: Branch? =
                    registry.frame(for: .settingsAddAIBot) != nil ? .bot
                    : (registry.frame(for: .settingsLocalCheck) != nil || registry.frame(for: .settingsLocalModel) != nil
                       || registry.frame(for: .settingsGetLMStudio) != nil) ? .local
                    : registry.frame(for: .settingsAPIKey) != nil ? .key : nil
                if let found {
                    self.setBranch(found)
                    return
                }
            }
        }
    }

    private func setBranch(_ new: Branch) {
        guard isRunning, guide == .setUpAI else { return }
        if branch == new, Self.branchIDs.contains(currentStop?.id ?? "") { return }
        branch = new
        stops = Array(stops.prefix(2)) + chain(for: new)
        go(to: 2)
    }

    // MARK: Detection

    /// Local AI is recommended when a local app already has a model, or this Mac is strong enough.
    private var recommendsLocal: Bool {
        guard let d = detection else { return false }
        return d.local != nil || d.advice.tier == .good || d.advice.tier == .great
    }

    func refreshDetection() async {
        guard !isDetecting else { return }
        isDetecting = true
        defer { isDetecting = false }
        let detector = ConnectionDetector.shared
        await detector.refresh()
        let mac = await Task.detached { MacCapability.current() }.value
        let advice = LocalModelAdvice.advise(for: mac)
        let bundleID = ProviderCatalog.localAppBundleID(for: .lmStudio)
        let installed = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } != nil
        let found = Detection(local: detector.readyLocals.first, botName: detector.readyBots.first?.name,
                              lmStudioInstalled: installed, advice: advice)
        if found != detection { detection = found }
    }

    // MARK: Moving

    private func go(to index: Int) {
        guard stops.indices.contains(index) else { return }
        confirmingStop = false
        currentIndex = index
        entered()
    }

    /// A stop is passed over when its moment already happened.
    private func shouldSkip(_ stop: HelperStop) -> Bool {
        if stop.isDone { return true }
        let registry = HelperAnchorRegistry.shared
        switch stop.id {
        case "tour.select": return registry.frame(for: .quoteCard) != nil   // a quote is already waiting
        case "tour.sidebar": return registry.frame(for: .askField) != nil   // the sidebar is already open
        default: return false
        }
    }

    private func firstShownIndex(from start: Int) -> Int? {
        var i = start
        while i < stops.count {
            if !shouldSkip(stops[i]) { return i }
            i += 1
        }
        return nil
    }

    private func entered() {
        guard let stop = currentStop else { return }
        switch stop.id {
        case "welcome", "local.check":
            Task { await refreshDetection() }
        case "choose":
            Task {
                await refreshDetection()
                skipChooseIfAlreadyChosen()
            }
        case "bot.connect":
            if case .connected = ConnectSession.shared.state { goToDone() }
        default:
            break
        }
    }

    /// "Start": opens Settings on the Model tab and moves to Choose a way.
    func beginSettingsSteps() {
        guard isRunning, guide == .setUpAI else { return }
        UserDefaults.standard.set("model", forKey: "settings.tab")
        Self.openSettingsWindow()
        branch = nil
        stops = setupHead()
        go(to: 1)
    }

    /// Set by HelperOverlay from SwiftUI's openSettings action.
    static var settingsOpener: (() -> Void)?

    static func openSettingsWindow() {
        if let settingsOpener { settingsOpener() } else { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        NSApp.activate()
    }

    private static func closeSettingsWindow() {
        let window = NSApp.windows.first { $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }
            ?? NSApp.keyWindow
        window?.performClose(nil)
    }

    // MARK: Stops (every string is a literal, so scripts/check_l10n.py can check it)

    /// Dynamic titles: they follow what was found and what Connect is doing.
    private func resolved(_ stop: HelperStop) -> HelperStop {
        var s = stop
        switch stop.id {
        case "welcome":
            if aiIsSetUp {
                s.instruction = L10n.tr("Your AI is already set up.")
                s.tip = L10n.tr("Click Start to change it.")
            }
        case "choose":
            if recommendsLocal {
                s.instruction = L10n.tr("Click Local model.")
                s.tip = L10n.tr("This Mac can run AI itself.")
            }
        case "bot.pick":
            switch addBotState {
            case .typedNew:
                s.anchor = .addBotConnect
                s.instruction = L10n.tr("Click Set Up.")
                s.tip = L10n.tr("Glossar looks for it on this Mac.")
                return s
            case .settingUp(let name):
                s.anchor = .addBotConnect
                s.instruction = L10n.tr("Setting up %@.", name)
                s.tip = L10n.tr("This can take a minute.")
                return s
            case .works:
                s.anchor = .addBotConnect
                s.instruction = L10n.tr("Click Use.")
                s.tip = L10n.tr("Then you can ask it anything.")
                return s
            case .noWay:
                s.anchor = .addBotConnect
                s.instruction = L10n.tr("Click Try Again.")
                s.tip = L10n.tr("Check that it's signed in first.")
                return s
            case .none:
                break
            }
            if HelperAnchorRegistry.shared.frame(for: .addBotFound) != nil {
                s.anchor = .addBotFound
                let shown = AddBotSheet.suggestions(detector: ConnectionDetector.shared, settings: SettingsStore.shared)
                if shown.count > 1 {
                    s.instruction = L10n.tr("Click Use next to the AI you want.")
                    s.tip = L10n.tr("These are already on this Mac.")
                } else {
                    s.instruction = L10n.tr("Click Use next to %@.", shown.first?.name ?? L10n.tr("your AI"))
                    s.tip = L10n.tr("It is already on this Mac.")
                }
            }
        case "bot.connect":
            switch ConnectSession.shared.state {
            case .idle, .connected:
                break
            case .running:
                s.instruction = L10n.tr("Setting up your AI.")
                s.tip = L10n.tr("This can take a minute.")
            case .needsUser:
                s.instruction = L10n.tr("Log in when your browser opens.")
                s.tip = L10n.tr("Then come back here.")
            case .failed:
                s.instruction = L10n.tr("That did not work.")
                s.tip = L10n.tr("Click Try Again, or choose another way.")
            }
        case "local.check":
            switch detection?.advice.tier {
            case .tooSlow:
                s.instruction = L10n.tr("This Mac may be too slow.")
                s.tip = L10n.tr("Try AI Bot instead.")
            case .small:
                s.instruction = L10n.tr("This Mac can run small AI.")
            case .good, .great:
                s.instruction = L10n.tr("This Mac is strong enough.")
            case nil:
                s.instruction = L10n.tr("Looking at this Mac\u{2026}")
                s.tip = ""
            }
        default:
            break
        }
        return s
    }

    private func setupHead() -> [HelperStop] {
        [HelperStop(id: "welcome", anchor: nil,
                    instruction: reason == .firstLaunch ? L10n.tr("Welcome to Glossar. Let's set up your AI.")
                                                        : L10n.tr("Let's set up your AI."),
                    tip: L10n.tr("It takes about two clicks."),
                    content: .recommendation),
         HelperStop(id: "choose", anchor: .settingsConnectWith,
                    instruction: L10n.tr("Click AI Bot."),
                    tip: L10n.tr("It uses a plan you pay for."),
                    advancesOn: .connectChoiceShown)]
    }

    private func chain(for branch: Branch) -> [HelperStop] {
        switch branch {
        case .bot:
            return [HelperStop(id: "bot.add", anchor: .settingsAddAIBot,
                               instruction: L10n.tr("Click Add AI Bot."),
                               tip: L10n.tr("A window opens."),
                               advancesOn: .addBotOpened),
                    HelperStop(id: "bot.pick", anchor: .addBotPlanList,
                               instruction: L10n.tr("Type the name of your AI app."),
                               tip: L10n.tr("Then click Connect. Glossar sets it up for you."),
                               advancesOn: .planChosen),
                    HelperStop(id: "bot.connect", anchor: .addBotConnect,
                               instruction: L10n.tr("Click Connect."),
                               tip: L10n.tr("Your Mac may ask for its password."),
                               content: .connecting, advancesOn: .aiConnected)]
        case .local:
            var list = [HelperStop(id: "local.check", anchor: .settingsLocalCheck,
                                   instruction: L10n.tr("This Mac is strong enough."),
                                   tip: L10n.tr("Click Next."))]
            if let d = detection, d.local == nil, !d.lmStudioInstalled, d.advice.tier != .tooSlow {
                list.append(HelperStop(id: "local.get", anchor: .settingsGetLMStudio,
                                       instruction: L10n.tr("Click Get LM Studio."),
                                       tip: L10n.tr("It is a free app. Open it, then come back.")))
            }
            list.append(HelperStop(id: "local.model", anchor: .settingsLocalModel,
                                   instruction: L10n.tr("Choose a model."),
                                   tip: L10n.tr("LM Studio must be open."),
                                   advancesOn: .aiConnected))
            return list
        case .key:
            return [HelperStop(id: "key", anchor: .settingsAPIKey,
                               instruction: L10n.tr("Paste your key here."),
                               tip: L10n.tr("It is a paid key from an AI company."),
                               advancesOn: .aiConnected)]
        }
    }

    private func doneStop() -> HelperStop {
        HelperStop(id: "done", anchor: nil,
                   instruction: L10n.tr("Your AI is ready."),
                   tip: L10n.tr("Close Settings to start reading."),
                   advancesOn: .settingsClosed)
    }

    private func tourStops() -> [HelperStop] {
        [HelperStop(id: "tour.select", anchor: .documentPage,
                    instruction: L10n.tr("Select some words on the page."),
                    tip: L10n.tr("They appear as a quote in the sidebar."),
                    advancesOn: .textSelected),
         HelperStop(id: "tour.sidebar", anchor: .sidebarToggle,
                    instruction: L10n.tr("Click this button to open the sidebar."),
                    tip: L10n.tr("Your question box is inside."),
                    advancesOn: .sidebarOpened),
         HelperStop(id: "tour.ask", anchor: .askField,
                    instruction: L10n.tr("Type a question, then press Return."),
                    tip: L10n.tr("The answer appears above the box."),
                    advancesOn: .questionAsked),
         HelperStop(id: "tour.box", anchor: .documentPage,
                    instruction: L10n.tr("Hold Option and drag a box around a picture."),
                    tip: L10n.tr("Then ask about it.")),
         HelperStop(id: "tour.ready", anchor: nil,
                    instruction: L10n.tr("You're ready."),
                    tip: L10n.tr("Select any words to ask about them."))]
    }
}
