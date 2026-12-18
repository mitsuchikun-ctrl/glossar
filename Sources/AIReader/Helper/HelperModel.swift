import AppKit
import Foundation
import Observation
import ReaderCore

// The helper's state. Script: (every line is one short sentence starting with the
// action; a second line only warns). The guide layer reads this model (stops, currentIndex, position, next/back/
// skip); hooks in ReaderWindow, Settings and Add AI Bot call it. One-time tips live in TipCenter and are shown
// through the same label and ring (`currentStop` falls back to the tip when no guide runs).

/// The three guides of the helper. Each starts on its own.
enum HelperGuide: Hashable, Sendable {
    /// Welcome card, then the real Settings page, then "Your AI is ready!" (no counter).
    case setUpAI
    /// The User Guide: select, sidebar, ask, Box, roles, pin, "Happy reading!", then "See more?" (counts "n of 7").
    case readingTour
    /// "Show me more": eight optional steps, offered at the end of the User Guide.
    case moreTour
}

/// The helper: one guide at a time, shown on the front Glossar window. Setup points at the real Settings
/// controls; connecting itself is done by `ConnectSession` (the Add AI Bot sheet). Nothing is installed or
/// switched without a click.
@MainActor @Observable
final class HelperModel {
    /// Set by the Add AI Bot window (AddBotSheet) so the guide follows Set Up.
    var addBotState: AddBotGuideState = .none {
        didSet {
            if case .installCLI = addBotState { return }
            leftForOfficialGuide = false
            backFromOfficialGuide = false
        }
    }
    static let shared = HelperModel()

    /// UserDefaults keys: true once that guide was skipped or finished.
    static let finishedKey = "setupHelperFinished"
    static let tourFinishedKey = "readingTourFinished"

    /// The way picked in Settings (what the chain of stops is about).
    private enum Branch: Hashable { case bot, local, key }

    /// What was found on this Mac (cheap, local only).
    struct Detection: Equatable {
        var local: ConnectionDetector.LocalFinding?
        /// The first AI app that is installed and signed in (the welcome card offers it).
        var bot: ToolRecipe?
        var lmStudioInstalled: Bool
        var advice: LocalModelAdvice
    }

    private(set) var stops: [HelperStop] = []
    private(set) var currentIndex = 0
    private(set) var isRunning = false
    private(set) var guide: HelperGuide = .setUpAI
    private(set) var detection: Detection?
    /// True after "Stop setup" was pressed during a running connect; the label asks once.
    private(set) var confirmingStop = false
    /// Under `--demo-helper` nothing real is switched; this is the run's own "AI is set up".
    private(set) var connectedInDemo = false
    /// The user opened the official install page and came back to Glossar ("Click Set Up." follows).
    private(set) var backFromOfficialGuide = false
    /// Stops of the running guide that were passed over (their moment had already happened); the "n of m" counter
    /// leaves them out.
    private(set) var passedOver: Set<String> = []

    @ObservationIgnored private var branch: Branch?
    @ObservationIgnored private var chainStart = 1
    @ObservationIgnored private var branchTask: Task<Void, Never>?
    @ObservationIgnored private var isDetecting = false
    @ObservationIgnored private var autoStartChecked = false
    @ObservationIgnored private var chainTourAfterSetup = false
    @ObservationIgnored private var leftForOfficialGuide = false
    @ObservationIgnored private var appObservers: [any NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                if case .installCLI = HelperModel.shared.addBotState { HelperModel.shared.leftForOfficialGuide = true }
            }
        })
        appObservers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                let model = HelperModel.shared
                if model.leftForOfficialGuide { model.backFromOfficialGuide = true }
            }
        })
    }

    /// The current stop, with titles that follow what is happening (found bot, connect progress, Mac check).
    /// With no guide running it is the one-time tip on screen, if any.
    var currentStop: HelperStop? {
        guard isRunning else { return TipCenter.shared.stop }
        guard stops.indices.contains(currentIndex) else { return nil }
        return resolved(stops[currentIndex])
    }

    /// A one-time tip is on screen (no guide runs).
    var isShowingTip: Bool { !isRunning && TipCenter.shared.stop != nil }

    /// "n of m" for the User Guide and the "Show me more" tour: only the stops that are shown count. The AI Setup
    /// Guide and the closing "See more?" card have no counter.
    func counter(for stop: HelperStop) -> (index: Int, count: Int)? {
        guard stop.id.hasPrefix("tour.") || stop.id.hasPrefix("more.") else { return nil }
        let counted = stops.filter { ($0.id.hasPrefix("tour.") || $0.id.hasPrefix("more.")) && !passedOver.contains($0.id) }
        guard let at = counted.firstIndex(where: { $0.id == stop.id }) else { return nil }
        return (at + 1, counted.count)
    }

    /// 1-based position and count of the stops.
    var position: (index: Int, count: Int) { (currentIndex + 1, stops.count) }
    var canGoBack: Bool { isRunning && currentIndex > 0 }

    /// The AI app the welcome card offers.
    var foundBotName: String? { detection?.bot?.name }

    /// Title of the label's secondary button.
    var skipTitle: String {
        connectIsRunning ? L10n.tr("Stop setup") : L10n.tr("Skip")
    }

    /// The last card of a guide: its primary button closes the guide (Start reading / Done).
    var isLastStop: Bool {
        guard isRunning, let stop = currentStop else { return false }
        if guide == .setUpAI { return stop.id == "done" }
        if guide == .moreTour { return firstShownIndex(from: currentIndex + 1, recording: false) == nil }
        return stop.id != "offer" && currentIndex == stops.count - 1
    }

    /// Title of the label's primary button on the last card.
    var lastButtonTitle: String {
        currentStop?.id == "done" ? L10n.tr("Start reading") : L10n.tr("Done")
    }

    /// Cards that draw all their own buttons (the label's Skip / Back / Next row is hidden).
    var ownsButtons: Bool {
        guard let id = currentStop?.id else { return false }
        return id == "welcome" || id == "offer"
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

    /// Called by ReaderWindow when a document finished loading. First launch, once:
    /// no AI yet → AI Setup Guide, then the User Guide; AI works → the User Guide only.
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
        // The guide points at the page: get Settings out of the way first (only Settings, never a document).
        Self.closeSettingsWindow()
        start(.readingTour, reason: .settingsStartAgain)
    }

    /// "Show me" at the end of the User Guide.
    func showMore() {
        markTourFinished()
        start(.moreTour, reason: .settingsStartAgain)
    }

    func start(_ guide: HelperGuide, reason: HelperStartReason) {
        // A demo never starts a guide BY ITSELF (documentDidOpen checks autoStartAllowed), but the restart buttons
        // always work: an explicit click must never do nothing (owner bug report 2026-12-12).
        if reason == .firstLaunch, !Self.autoStartAllowed { return }
        TipCenter.shared.cancelPending()
        branchTask?.cancel()
        branch = nil
        confirmingStop = false
        if guide == .readingTour { chainTourAfterSetup = false }
        self.guide = guide
        passedOver = []
        switch guide {
        case .setUpAI:
            chainStart = 1
            stops = [welcomeStop()]
            currentIndex = 0
        case .readingTour:
            stops = tourStops()
            currentIndex = firstShownIndex(from: 0) ?? 0
        case .moreTour:
            stops = moreStops()
            if let first = firstShownIndex(from: 0) {
                currentIndex = first
            } else {
                stops.append(moreEndStop())
                currentIndex = stops.count - 1
            }
        }
        isRunning = true
        entered()
        Task { await refreshDetection() }
    }

    func next() {
        guard isRunning else { return }
        guard let i = firstShownIndex(from: currentIndex + 1) else {
            if guide == .moreTour, currentStop?.id != "end.more" {
                stops.append(moreEndStop())
                go(to: stops.count - 1)
            } else {
                finish()
            }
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

    /// The label's primary button on the last card: Start reading (closes Settings) or Done.
    func pressLast() {
        if currentStop?.id == "done" {
            Self.closeSettingsWindow()
            advanceFromDone()
        } else {
            finish()
        }
    }

    /// Ends the running guide and marks it finished. Finishing setup starts the User Guide on first launch.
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
        case .moreTour:
            break
        }
    }

    private func markSetupFinished() {
        if !LaunchOptions.isDemo { UserDefaults.standard.set(true, forKey: Self.finishedKey) }
    }

    private func markTourFinished() {
        if !LaunchOptions.isDemo { UserDefaults.standard.set(true, forKey: Self.tourFinishedKey) }
    }

    // MARK: The welcome card's choices

    /// [Use <app>]: sets the found AI app up in one click, without opening Settings.
    func useFoundBot() {
        guard isRunning, guide == .setUpAI, let bot = detection?.bot else { return }
        SettingsStore.shared.useBot(bot) // posts .aiConnected (ignored on this card); writes nothing in a demo
        if LaunchOptions.demoHelper { connectedInDemo = true }
        goToDone()
    }

    /// [Start] (nothing found): Settings at AI Bot.
    func startWithBot() {
        guard isRunning, guide == .setUpAI else { return }
        enter(.bot, in: .aiBot, head: 1)
    }

    /// [Other ways…]: "Choose a way."
    func showOtherWays() {
        guard isRunning, guide == .setUpAI else { return }
        stops = [welcomeStop(), chooseStop()]
        go(to: 1)
    }

    /// [API key] on "Choose a way."
    func chooseAPIKey() {
        guard isRunning, guide == .setUpAI else { return }
        enter(.key, in: .api, head: 2)
    }

    /// [On this Mac] on "Choose a way."
    func chooseLocal() {
        guard isRunning, guide == .setUpAI else { return }
        enter(.local, in: .local, head: 2)
    }

    /// [AI app] on "This Mac is too slow."
    func useAIAppInstead() {
        guard isRunning, guide == .setUpAI else { return }
        stops = [welcomeStop(), chooseStop()]
        enter(.bot, in: .aiBot, head: 2)
    }

    /// Opens Settings on `section` and shows that way's steps (the stops before `head` stay as they are).
    private func enter(_ new: Branch, in section: ConnectionType, head: Int) {
        branchTask?.cancel()
        branch = new
        chainStart = head
        SettingsStore.shared.requestedConnection = section
        Self.openSettingsWindow()
        stops = Array(stops.prefix(head)) + chain(for: new)
        go(to: head)
    }

    // MARK: Events

    /// Hooks in ReaderWindow, Settings and the Add AI Bot sheet call this.
    func notify(_ event: HelperEvent) {
        if event == .aiConnected, LaunchOptions.demoHelper { connectedInDemo = true }
        TipCenter.shared.handle(event)
        guard isRunning, let stop = currentStop else { return }
        guard guide == .setUpAI else {
            guard stop.advancesOn == event else { return }
            if guide == .moreTour {
                // Let the controls the event just revealed register their places before the next step is picked.
                let id = stop.id
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    if let self, self.isRunning, self.currentStop?.id == id { self.next() }
                }
            } else {
                next()
            }
            return
        }
        let id = stop.id
        switch event {
        case .aiConnected:
            if id != "welcome", id != "done" { goToDone() }
        case .connectChoiceShown:
            if Self.branchIDs.contains(id) { resolveBranch() }
        case .addBotOpened:
            if id == "bot.add" { next() }
        case .planChosen:
            if id == "bot.pick" { next() }
        case .addBotClosed:
            // Closed without a working AI (Cancel) or sent on to API settings: look at what Settings shows now.
            if id == "bot.pick" || id == "bot.connect" {
                branch = nil
                resolveBranch()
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
        stops = Array(stops.prefix(chainStart)) + chain(for: new)
        go(to: chainStart)
    }

    // MARK: Detection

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
        let settings = SettingsStore.shared
        let bots = detector.readyBots
        let found = Detection(local: detector.readyLocals.first,
                              bot: bots.first { !settings.isUsing($0) } ?? bots.first,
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
        case "tour.select": return registry.frame(for: .quoteCard) != nil // a quote is already waiting
        case "tour.sidebar": return registry.frame(for: .askField) != nil // the sidebar is already open
        case "more.1": return registry.frame(for: .bilingualLayout) != nil // Bilingual is already on
        default:
            // "Show me more" never points at nothing: a step whose control isn't on screen is skipped.
            if stop.id.hasPrefix("more."), let anchor = stop.anchor { return registry.frame(for: anchor) == nil }
            return false
        }
    }

    private func firstShownIndex(from start: Int, recording: Bool = true) -> Int? {
        var i = start
        while i < stops.count {
            if !shouldSkip(stops[i]) { return i }
            if recording { passedOver.insert(stops[i].id) }
            i += 1
        }
        return nil
    }

    private func moreEndStop() -> HelperStop {
        HelperStop(id: "end.more", anchor: nil, instruction: L10n.tr("Done."), tip: "")
    }

    private func entered() {
        guard let stop = currentStop else { return }
        switch stop.id {
        case "welcome", "local.check":
            Task { await refreshDetection() }
        case "bot.connect":
            if case .connected = ConnectSession.shared.state { goToDone() }
        default:
            break
        }
    }

    /// Set by HelperOverlay from SwiftUI's openSettings action.
    static var settingsOpener: (() -> Void)?

    static func openSettingsWindow() {
        if let settingsOpener { settingsOpener() } else { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        NSApp.activate()
    }

    /// Closes the Settings window if one is open (never a document window).
    private static func closeSettingsWindow() {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }?
            .performClose(nil)
    }

    // MARK: Stops (every string is a literal, so scripts/check_l10n.py can check it)

    /// Dynamic lines: they follow what was found and what Add AI Bot / Connect is doing.
    private func resolved(_ stop: HelperStop) -> HelperStop {
        var s = stop
        switch stop.id {
        case "welcome":
            if let name = foundBotName { s.instruction = L10n.tr("Use %@?", name) }
        case "bot.pick":
            resolveBotPick(&s)
        case "bot.connect":
            switch ConnectSession.shared.state {
            case .idle, .connected:
                break
            case .running:
                s.instruction = L10n.tr("Setting up\u{2026}")
                if ConnectSession.shared.mayAskForPassword { s.tip = L10n.tr("Your Mac may ask for its password.") }
            case .needsUser(let message):
                let session = ConnectSession.shared
                if session.installerOpen {
                    s.instruction = L10n.tr("Finish the Node.js installer.")
                } else if session.signInCode != nil {
                    s.instruction = L10n.tr("Scan the code with Doubao.")
                } else if session.selectedPlan == .gemini {
                    s.instruction = message // the sheet's own instruction (get the app / log in)
                } else if session.selectedPlan == .doubao {
                    s.instruction = L10n.tr("Setting up\u{2026}")
                } else {
                    s.instruction = L10n.tr("Sign in on the page that opened.")
                }
            case .failed:
                s.instruction = L10n.tr("Didn't work. Click Try Again.")
            }
        case "local.check":
            if let advice = detection?.advice {
                s.instruction = advice.tier == .tooSlow
                    ? L10n.tr("This Mac is too slow. Use an AI app instead.")
                    : L10n.tr("Get a model of about %@.", advice.suggestedSize)
            } else {
                s.instruction = L10n.tr("Looking at this Mac\u{2026}")
            }
        case "key":
            if case .failed(let error) = SettingsStore.shared.status, case .badAPIKey = error {
                s.instruction = L10n.tr("Key didn't work. Paste it again.")
            } else if HelperAnchorRegistry.shared.frame(for: .settingsGetAPIKey) != nil {
                // Script: "1 (no key yet) — Click Get API key." shown as the one extra line under step 1.
                s.tip = L10n.tr("No key yet? Click Get API key.")
            }
        default:
            break
        }
        return s
    }

    /// The Add AI Bot window's own state picks the line and the ring.
    private func resolveBotPick(_ s: inout HelperStop) {
        switch addBotState {
        case .typedKnown:
            s.anchor = .addBotConnect
            s.instruction = L10n.tr("Click Connect.")
        case .typedNew:
            s.anchor = .addBotConnect
            s.instruction = L10n.tr("Click Set Up.")
        case .settingUp:
            s.anchor = .addBotConnect
            s.instruction = L10n.tr("Setting up\u{2026}")
        case .works:
            s.anchor = .addBotConnect
            s.instruction = L10n.tr("Click Use.")
        case .noWay:
            s.anchor = .addBotConnect
            s.instruction = L10n.tr("Didn't work. Click Try Again.")
        case .installCLI:
            if backFromOfficialGuide {
                s.anchor = .addBotConnect
                s.instruction = L10n.tr("Click Set Up.")
            } else {
                s.anchor = .addBotOfficialGuide
                s.instruction = L10n.tr("Install its command-line version.")
            }
        case .apiOnly:
            s.anchor = .addBotOpenAPI
            s.instruction = L10n.tr("This one works with an API key.")
        case .signingIn(let name):
            s.anchor = .addBotConnect
            if case .qrCode = AIAppCatalog.match(name)?.signIn {
                s.instruction = L10n.tr("Scan the code with Doubao.")
            } else {
                s.instruction = L10n.tr("Sign in on the page that opened.")
            }
        case .none:
            if HelperAnchorRegistry.shared.frame(for: .addBotFound) != nil {
                s.anchor = .addBotFound
                s.instruction = L10n.tr("Click Use next to one.")
            }
        }
    }

    private func welcomeStop() -> HelperStop {
        HelperStop(id: "welcome", anchor: nil, instruction: L10n.tr("Connect your AI."), tip: "", content: .recommendation)
    }

    private func chooseStop() -> HelperStop {
        HelperStop(id: "choose", anchor: nil, instruction: L10n.tr("Choose a way."), tip: "", content: .recommendation)
    }

    private func chain(for branch: Branch) -> [HelperStop] {
        switch branch {
        case .bot:
            return [HelperStop(id: "bot.add", anchor: .settingsAddAIBot,
                               instruction: L10n.tr("Click Add AI Bot."), tip: "",
                               advancesOn: .addBotOpened),
                    HelperStop(id: "bot.pick", anchor: .addBotPlanList,
                               instruction: L10n.tr("Type your AI app's name."), tip: "",
                               advancesOn: .planChosen),
                    HelperStop(id: "bot.connect", anchor: .addBotConnect,
                               instruction: L10n.tr("Click Connect."), tip: "",
                               content: .connecting, advancesOn: .aiConnected)]
        case .local:
            var list = [HelperStop(id: "local.check", anchor: .settingsLocalCheck,
                                   instruction: L10n.tr("Looking at this Mac\u{2026}"), tip: "",
                                   content: .recommendation)]
            if let d = detection, d.local == nil, !d.lmStudioInstalled, d.advice.tier != .tooSlow {
                list.append(HelperStop(id: "local.get", anchor: .settingsGetLMStudio,
                                       instruction: L10n.tr("Click Get LM Studio."), tip: ""))
            }
            list.append(HelperStop(id: "local.model", anchor: .settingsLocalModel,
                                   instruction: L10n.tr("Pick a model. Keep LM Studio open."), tip: "",
                                   advancesOn: .aiConnected))
            return list
        case .key:
            return [HelperStop(id: "key", anchor: .settingsAPIKey,
                               instruction: L10n.tr("Paste your API key."), tip: "",
                               advancesOn: .aiConnected)]
        }
    }

    private func doneStop() -> HelperStop {
        HelperStop(id: "done", anchor: nil, instruction: L10n.tr("Your AI is ready!"), tip: "",
                   advancesOn: .settingsClosed)
    }

    private func tourStops() -> [HelperStop] {
        [HelperStop(id: "tour.select", anchor: .documentPage,
                    instruction: L10n.tr("Select some words."), tip: "", advancesOn: .textSelected),
         HelperStop(id: "tour.sidebar", anchor: .sidebarToggle,
                    instruction: L10n.tr("Click to open your AI."), tip: "", advancesOn: .sidebarOpened),
         HelperStop(id: "tour.ask", anchor: .askField,
                    instruction: L10n.tr("Type a question. Press Return."), tip: "", advancesOn: .questionAsked),
         HelperStop(id: "tour.box", anchor: .toolbarBox,
                    instruction: L10n.tr("Click Box, drag around a picture, ask beside it."), tip: "",
                    advancesOn: .boxDrawn),
         HelperStop(id: "tour.role", anchor: .roleMenu,
                    instruction: L10n.tr("Click to choose who answers."), tip: ""),
         HelperStop(id: "tour.pin", anchor: .pinButton,
                    instruction: L10n.tr("Click the pin to save. Click again to remove."), tip: ""),
         HelperStop(id: "tour.ready", anchor: nil, instruction: L10n.tr("Happy reading!"), tip: ""),
         HelperStop(id: "offer", anchor: nil, instruction: L10n.tr("See more?"), tip: "", content: .recommendation)]
    }

    private func moreStops() -> [HelperStop] {
        [HelperStop(id: "more.1", anchor: .bilingualButton,
                    instruction: L10n.tr("Click Bilingual to see the translation."), tip: "",
                    advancesOn: .bilingualShown),
         HelperStop(id: "more.2", anchor: .bilingualLayout,
                    instruction: L10n.tr("Choose: under each paragraph or side by side."), tip: ""),
         HelperStop(id: "more.3", anchor: .bilingualLanguage,
                    instruction: L10n.tr("Choose the language."), tip: ""),
         HelperStop(id: "more.4", anchor: nil,
                    instruction: L10n.tr("Word, EPUB and web pages open too. \u{2318}T opens a new tab."), tip: ""),
         HelperStop(id: "more.5", anchor: .translateExplain,
                    instruction: L10n.tr("Click to translate or explain the selection."), tip: ""),
         HelperStop(id: "more.6", anchor: .chatQuote,
                    instruction: L10n.tr("Click a quote to jump to the page."), tip: ""),
         HelperStop(id: "more.7", anchor: .summarizeButton,
                    instruction: L10n.tr("Click to summarize the document."), tip: ""),
         HelperStop(id: "more.8", anchor: .roleMenu,
                    instruction: L10n.tr("Clear Chat is in this menu."), tip: "")]
    }
}
