import ReaderCore
import AppKit
import SwiftUI

/// Settings window: standard Mac tabs, Model and General (owner decision 2026-12-10).
struct SettingsView: View {
    enum Tab: String { case model, general }
    @AppStorage("settings.tab") private var tab: Tab = .model
    @State private var settings = SettingsStore.shared

    var body: some View {
        TabView(selection: $tab) {
            ModelSettingsView()
                .tabItem { Label(L10n.tr("Model"), systemImage: "cpu") }
                .tag(Tab.model)
            GeneralSettingsView()
                .tabItem { Label(L10n.tr("General"), systemImage: "gearshape") }
                .tag(Tab.general)
        }
        // The first-launch card and "Open Settings…" links go straight to Model.
        .onAppear {
            if settings.requestedConnection != nil { tab = .model }
            HelperModel.shared.notify(.settingsOpened)
        }
        .onChange(of: settings.requestedConnection) { _, wanted in if wanted != nil { tab = .model } }
        .background(WindowCloseWatcher { HelperModel.shared.notify(.settingsClosed) })
    }
}

/// Calls `onClose` when the window that holds this view closes (not when a sheet on it does).
private struct WindowCloseWatcher: NSViewRepresentable {
    let onClose: @MainActor () -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onClose = onClose
        let window = view.window
        DispatchQueue.main.async { coordinator.watch(window) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var onClose: @MainActor () -> Void = {}
        private var window: NSWindow?
        private var observer: (any NSObjectProtocol)?

        func watch(_ new: NSWindow?) {
            guard let new, new !== window else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            window = new
            observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: new,
                                                              queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
        }
    }
}

/// Model tab: how answers are made (API, AI Bot or Local model).
///
/// The tab keeps one height whichever of the three is shown, so switching never resizes the window: hidden
/// copies of the tab (`measuring`) lay out each section off screen and report their heights, and the tab is as
/// tall as the tallest (it grows when a section grows, e.g. the Ollama notes, and never shrinks while open).
struct ModelSettingsView: View {
    /// Set on the hidden copies that only measure one section; nil for the tab the user sees.
    var measuring: ConnectionType?
    /// The Mac check, shared with the measuring copies (they don't run it themselves).
    var sharedMac: MacCapability?
    /// Measuring copies report the height their section needs.
    var onHeight: (CGFloat) -> Void = { _ in }

    init(measuring: ConnectionType? = nil, sharedMac: MacCapability? = nil, onHeight: @escaping (CGFloat) -> Void = { _ in }) {
        self.measuring = measuring
        self.sharedMac = sharedMac
        self.onHeight = onHeight
        _section = State(initialValue: measuring ?? SettingsStore.shared.provider.connectionType)
    }

    @State private var settings = SettingsStore.shared
    @State private var detector = ConnectionDetector.shared
    @State private var bots = ToolRecipeStore.shared
    /// Which of the three choices is shown. Showing one doesn't switch the model; picking something in it does.
    @State private var section: ConnectionType
    /// The tallest height any section has needed so far.
    @State private var tallest: CGFloat = 0
    @State private var keyDraft = ""
    /// Answer to "Which service is this key from?".
    @State private var pickedService: ProviderKind?
    @State private var serverDraft = SettingsStore.shared.customServer
    @State private var showAddBot = false
    /// Room the Add AI Bot sheet needs inside the Settings window (its found list, name box, Connect and Cancel).
    private static let addBotRoom: CGFloat = 470
    @State private var ownMac: MacCapability?
    @FocusState private var urlFocused: Bool
    @FocusState private var serverFocused: Bool
    @FocusState private var connectionFocused: Bool
    @Environment(\.openURL) private var openURL

    private var mac: MacCapability? { measuring == nil ? ownMac : sharedMac }

    private var isActive: Bool { settings.provider.connectionType == section }

    /// A check mark in the segment of the connection that answers; the picker itself only switches the view.
    private func segmentLabel(_ name: String, _ type: ConnectionType) -> String {
        settings.isConfigured && settings.provider.connectionType == type ? "\(name) \u{2713}" : name
    }

    var body: some View {
        if measuring != nil {
            form
                .formStyle(.grouped)
                .scrollDisabled(true)
                .frame(width: 480)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: onHeight)
        } else {
            visibleTab
        }
    }

    private var visibleTab: some View {
        form
            .formStyle(.grouped)
            .defaultFocus($connectionFocused, true)
            .scrollDisabled(true)
            .frame(width: 480)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { tallest = max(tallest, $0) }
            // A sheet can't be taller than its window: while Add AI Bot is open the tab is tall enough for it, so its
            // Connect and Cancel buttons are never cut off (v0.4 review).
            .frame(minHeight: showAddBot ? max(tallest, Self.addBotRoom) : tallest, alignment: .top)
            .background(alignment: .top) { measurers }
            .task(id: settings.provider) { await settings.loadModels() }
            .task(id: section) { if section != .api { await detector.refresh() } }
            .task(id: section) {
                if section == .local, ownMac == nil { ownMac = await Task.detached { MacCapability.current() }.value }
            }
            .task {
                await bots.reload()
                settings.migrateEnabledCustomBots(bots.bots)
            }
            .sheet(isPresented: $showAddBot, onDismiss: { Task { await detector.refresh() } }) {
                AddBotSheet(onEnabled: { recipe in
                    // Use first: the guide hears "connected" before the sheet's "closed", so it never steps back to
                    // "Click Add AI Bot" while the list refreshes.
                    settings.useBot(recipe)
                    showAddBot = false
                    Task { await detector.refresh() }
                })
            }
            .onAppear {
                openRequestedSection()
                connectionFocused = true
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
            .onChange(of: settings.requestedConnection) { _, _ in openRequestedSection() }
            .onChange(of: settings.provider) { _, new in section = new.connectionType }
            // A model chosen for a local app counts as "AI connected" for the setup guide.
            .onChange(of: settings.currentModel) { _, model in
                if section == .local, isActive, !model.isEmpty, settings.isConfigured { HelperModel.shared.notify(.aiConnected) }
            }
    }

    /// One invisible copy of the tab per section; they only report how tall their section is.
    private var measurers: some View {
        ZStack(alignment: .top) {
            ForEach(ConnectionType.allCases) { type in
                ModelSettingsView(measuring: type, sharedMac: mac) { tallest = max(tallest, $0) }
            }
        }
        .opacity(0)
        .disabled(true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .environment(\.helperAnchorsEnabled, false)
    }

    private var form: some View {
        Form {
            Section {
                HStack {
                    Button(L10n.tr("Restart AI Setup Guide")) { HelperModel.shared.startSetUpAI() }
                        .quietAction()
                        .helperAnchor(.settingsSetUpAI)
                    Spacer(minLength: 0)
                }
                Picker(L10n.tr("Connect with"), selection: Binding(get: { section }, set: { new in
                    section = new
                    HelperModel.shared.notify(.connectChoiceShown)
                })) {
                    Text(segmentLabel(L10n.tr("API"), .api)).tag(ConnectionType.api)
                    Text(segmentLabel(L10n.tr("AI Bot"), .aiBot)).tag(ConnectionType.aiBot)
                    Text(segmentLabel(L10n.tr("Local model"), .local)).tag(ConnectionType.local)
                }
                .pickerStyle(.segmented)
                .focused($connectionFocused)
            }
            switch section {
            case .api: apiSection
            case .aiBot: botSection
            case .local: localSection
            }
        }
    }

    /// A section asked for (first-launch card) wins; otherwise show the connection in use.
    private func openRequestedSection() {
        if let wanted = settings.requestedConnection {
            section = wanted
            settings.requestedConnection = nil
        } else {
            section = settings.provider.connectionType
        }
    }

    // MARK: API

    private var guess: KeyServiceGuess { KeyServiceGuess.guess(apiKey: keyDraft) }

    /// Where a typed key goes: a recognised service first (never send a Claude key to a custom server), then the
    /// custom server when one is set, else the service the user picked.
    private var keyTarget: ProviderKind? {
        if case .known(let kind) = guess { return kind }
        if settings.provider == .custom && !settings.customServer.isEmpty { return .custom }
        return pickedService
    }

    /// The service shown as a result: the one the key being typed belongs to, else the one in use.
    private var shownService: ProviderKind? {
        if !keyDraft.isEmpty { return keyTarget }
        return isActive && settings.keySaved ? settings.provider : nil
    }

    @ViewBuilder
    private var apiSection: some View {
        Section {
            keyRow
            if !keyDraft.isEmpty, guess != .unknown || settings.provider != .custom || settings.customServer.isEmpty {
                keyServiceLine
            } else if keyDraft.isEmpty, isActive, settings.keySaved, settings.provider != .custom {
                savedServiceLine
            }
            if let kind = shownService, let url = kind.preset.keyPageURL {
                Button(L10n.tr("Get API key \u{2197}")) { openURL(url) }
                    .helperAnchor(.settingsGetAPIKey)
                    .quietAction()
            }
            if isActive && (settings.keySaved || settings.provider == .custom) {
                modelRow
                // No key typed yet (e.g. right after [Open API settings]): a "key rejected" line would only confuse.
                if settings.keySaved || !Self.isBadKey(settings.status) { statusRow }
            }
            // One row (owner 2026-12-10): empty = the service's own address; a value = your own server.
            TextField(L10n.tr("Server address"), text: $serverDraft, prompt: Text(L10n.tr("Optional")))
                .textContentType(.URL)
                .autocorrectionDisabled()
                .focused($serverFocused)
                .onSubmit { settings.setCustomServer(serverDraft) }
                // [Open API settings] fills the address in from outside: follow it.
                .onChange(of: settings.customServer) { _, new in if !serverFocused { serverDraft = new } }
                // The section may have been hidden when [Open API settings] filled the address in.
                .onAppear { serverDraft = settings.customServer }
                .onChange(of: serverFocused) { _, focused in if !focused { settings.setCustomServer(serverDraft) } }
        }
    }

    /// The key is optional only for a server on this Mac.
    private var serverIsOnThisMac: Bool {
        let raw = settings.customServer.trimmingCharacters(in: .whitespaces)
        let host = (URL(string: raw.contains("://") ? raw : "http://" + raw)?.host ?? "").lowercased()
        return ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local")
    }

    private var keyRow: some View {
        HStack {
            SecureField(L10n.tr("API key"), text: $keyDraft,
                        prompt: Text(isActive && settings.keySaved ? L10n.tr("Saved in Keychain")
                                     : (settings.provider == .custom && serverIsOnThisMac ? L10n.tr("Optional") : L10n.tr("Paste your key"))))
                .textFieldStyle(.roundedBorder)
                .helperAnchor(.settingsAPIKey)
                .onSubmit(saveKey)
                .onChange(of: keyDraft) { _, _ in pickedService = nil }
            if !keyDraft.isEmpty {
                Button(L10n.tr("Save"), action: saveKey).disabled(keyTarget == nil)
            }
            if isActive && settings.keySaved && keyDraft.isEmpty {
                Button(L10n.tr("Remove")) { Task { await settings.removeKey() } }
            }
        }
    }

    /// "Claude key ✓", or the one question for look-alike keys. The key is never tried on any service.
    @ViewBuilder
    private var keyServiceLine: some View {
        switch guess {
        case .known(let kind):
            recognisedLine(kind)
        case .ambiguous(let choices):
            servicePicker(choices)
        case .unknown:
            servicePicker(KeyServiceGuess.apiServices)
        }
    }

    private func recognisedLine(_ kind: ProviderKind) -> some View {
        Label(L10n.tr("%@ key", kind.displayName), systemImage: "checkmark")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func servicePicker(_ choices: [ProviderKind]) -> some View {
        Picker(L10n.tr("Which service is this key from?"), selection: $pickedService) {
            Text(L10n.tr("Choose\u{2026}")).tag(ProviderKind?.none)
            ForEach(choices) { kind in Text(kind.displayName).tag(ProviderKind?.some(kind)) }
        }
    }

    /// The service in use; a menu only when keys for several services are saved.
    @ViewBuilder
    private var savedServiceLine: some View {
        let saved = settings.servicesWithKeys.filter { $0 != .custom }
        if saved.count > 1 {
            Picker(L10n.tr("Key"), selection: Binding(get: { settings.provider }, set: { settings.useService($0) })) {
                ForEach(saved) { kind in Text(L10n.tr("%@ key", kind.displayName)).tag(kind) }
            }
        } else {
            recognisedLine(settings.provider)
        }
    }

    private func saveKey() {
        guard let target = keyTarget else { return }
        let key = keyDraft
        keyDraft = ""
        pickedService = nil
        Task { await settings.saveKey(key, for: target) }
    }

    // MARK: AI Bot

    @ViewBuilder
    private var botSection: some View {
        Section {
            // Only the bots this user added; what is found on this Mac is offered inside Add AI Bot.
            ForEach(settings.shownBots(bots.bots)) { recipe in botRow(recipe) }
            Button(L10n.tr("Add AI Bot")) { showAddBot = true }
                .helperAnchor(.settingsAddAIBot)
        }
        if isActive {
            Section {
                Picker(L10n.tr("Model"), selection: Binding(get: { settings.currentModel }, set: { settings.currentModel = $0 })) {
                    Text(L10n.tr("Automatic")).tag("")
                    ForEach(botModels, id: \.self) { Text($0).tag($0) }
                }
                switch settings.status {
                case .toolMissing, .botMissing: statusRow
                default: EmptyView()
                }
            }
        }
    }

    /// The models the bot in use offers (its recipe's list, else the plan's fixed list).
    private var botModels: [String] {
        var list = bots.bots.first(where: settings.isUsing)?.models ?? []
        if list.isEmpty { list = settings.models }
        let current = settings.currentModel
        if !current.isEmpty && !list.contains(current) { list.insert(current, at: 0) }
        return list
    }

    private func botRow(_ recipe: ToolRecipe) -> some View {
        let status = detector.botStatus[recipe.id]
        let using = settings.isUsing(recipe)
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(recipe.name)
                    .foregroundStyle(status == .ready || using ? .primary : .secondary)
                Text(botStatusText(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                BotTestResult(recipeID: recipe.id)
            }
            Spacer()
            if status == .ready {
                BotTestControl(recipe: recipe, model: using ? settings.currentModel : "")
            }
            if using {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    .accessibilityLabel(L10n.tr("In use"))
            } else {
                if status == .ready {
                    Button(L10n.tr("Use")) { settings.useBot(recipe) }.controlSize(.small)
                }
                Button(L10n.tr("Remove")) { settings.removeBot(recipe.id) }.controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func botStatusText(_ status: BotStatus?) -> String {
        switch status {
        case nil: L10n.tr("Checking\u{2026}")
        case .ready: L10n.tr("\u{2713} Signed in")
        case .notInstalled: L10n.tr("Not installed. Install it and sign in, then come back.")
        case .notSignedIn(let hint): L10n.tr(hint)
        case .disabled: L10n.tr("Not enabled")
        }
    }

    // MARK: Local model

    @ViewBuilder
    private var localSection: some View {
        Section {
            macCheckCard
            if showsGetLMStudio {
                ActionBlock(message: L10n.tr("You need a free app called LM Studio.")) {
                    Button(L10n.tr("Get LM Studio")) { openURL(Self.lmStudioPage) }
                        .buttonStyle(.primaryAction)
                        .helperAnchor(.settingsGetLMStudio)
                }
            }
            let shown = detector.locals.filter { $0.state != .notRunning }
            if !detector.hasChecked {
                ProgressView().controlSize(.small)
            } else if shown.isEmpty {
                HStack {
                    Text(L10n.tr("Start LM Studio or Ollama, then come back."))
                        .foregroundStyle(.secondary)
                    Spacer()
                    refreshDetectionButton
                }
            } else {
                ForEach(shown) { found in localRow(found) }
            }
            if isActive {
                modelRow
                    .helperAnchor(.settingsLocalModel)
                statusRow
                if settings.provider == .ollama {
                    // Ollama's default context is short; a long "Characters sent" is cut off silently.
                    Text(L10n.tr("Ollama uses a short context by default; raise num_ctx or lower Characters sent."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if isActive {
            Section { serverRow }
        }
    }

    private static let lmStudioPage = URL(string: "https://lmstudio.ai")!

    /// Offered while no local app is running and LM Studio isn't installed, on a Mac that can run AI itself.
    private var showsGetLMStudio: Bool {
        guard detector.hasChecked, detector.locals.allSatisfy({ $0.state == .notRunning }) else { return false }
        if let mac = mac, LocalModelAdvice.advise(for: mac).tier == .tooSlow { return false }
        let bundleID = ProviderCatalog.localAppBundleID(for: .lmStudio)
        return bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } == nil
    }

    /// "Is this Mac strong enough?" in plain words, from the chip, memory and free space.
    @ViewBuilder
    private var macCheckCard: some View {
        if let mac = mac {
            let advice = LocalModelAdvice.advise(for: mac)
            Group {
                if advice.tier == .tooSlow {
                    // The one way out, same as the guide's [AI app]: the AI Bot choice, with the guide following.
                    ActionBlock(message: Self.verdict(advice.tier), framed: false) {
                        Button(L10n.tr("Use an AI app")) {
                            section = .aiBot
                            HelperModel.shared.useAIAppInstead()
                        }
                        .buttonStyle(.primaryAction)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.verdict(advice.tier)).font(.callout)
                        Text(L10n.tr("Download a model of about %@.", advice.suggestedSize))
                            .font(.caption).foregroundStyle(.secondary)
                        if advice.diskIsShort {
                            Text(L10n.tr("You need about %d GB of free space.", advice.diskNeededGB))
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .helperAnchor(.settingsLocalCheck)
        }
    }

    private static func verdict(_ tier: LocalModelAdvice.Tier) -> String {
        switch tier {
        case .tooSlow: L10n.tr("This Mac may be too slow for this.")
        case .small: L10n.tr("This Mac is strong enough for small AI.")
        case .good: L10n.tr("This Mac is strong enough.")
        case .great: L10n.tr("This Mac is very strong. Big AI runs well.")
        }
    }

    private var refreshDetectionButton: some View {
        Button { Task { await detector.refresh() } } label: {
            if detector.isChecking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
        }
        .buttonStyle(.borderless)
        .help(L10n.tr("Look again"))
        .accessibilityLabel(L10n.tr("Look again"))
        .disabled(detector.isChecking)
        .frame(width: 20)
    }

    @ViewBuilder
    private func localRow(_ found: ConnectionDetector.LocalFinding) -> some View {
        switch found.state {
        case .running(let model, _):
            HStack {
                Text(settings.provider == found.kind ? found.kind.displayName
                     : (model.map { "\(found.kind.displayName) \u{00B7} \($0)" } ?? found.kind.displayName))
                Spacer()
                if settings.provider == found.kind {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityLabel(L10n.tr("In use"))
                } else {
                    Button(L10n.tr("Use")) { settings.useLocal(found.kind, model: model) }.quietAction()
                }
            }
            .accessibilityElement(children: .combine)
        case .serverOff:
            Text(found.kind == .lmStudio
                 ? L10n.tr("LM Studio is open, but its server is off. In LM Studio, turn on Local Server.")
                 : L10n.tr("%@ is open, but its server is off. Start the server there.", found.kind.displayName))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .notRunning:
            EmptyView()
        }
    }

    private var serverRow: some View {
        TextField(L10n.tr("Server address"), text: Binding(get: { settings.currentURL }, set: { settings.currentURL = $0 }),
                  prompt: Text("https://…/v1"))
            .textContentType(.URL)
            .autocorrectionDisabled()
            .focused($urlFocused)
            .onSubmit { Task { await settings.loadModels() } }
            .onChange(of: urlFocused) { _, focused in if !focused { Task { await settings.loadModels() } } }
    }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            modelRowMain
            if settings.provider.isLocal,
               ModelTraits.thinks(settings.currentModel),
               let alt = settings.models.first(where: { $0 != settings.currentModel && ModelTraits.seenWithoutThinking($0) }) {
                Button(L10n.tr("Use %@", alt)) { settings.currentModel = alt }
                    .quietAction()
            }
        }
    }

    private var modelRowMain: some View {
        HStack {
            modelField
            Button { Task { await settings.loadModels() } } label: {
                if settings.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("Refresh model list"))
            .disabled(settings.isBusy)
            .frame(width: 20)
        }
    }

    @ViewBuilder
    private var modelField: some View {
        let binding = Binding(get: { settings.currentModel }, set: { settings.currentModel = $0 })
        if settings.provider == .custom {
            HStack {
                TextField(L10n.tr("Model"), text: binding, prompt: Text(L10n.tr("Model name")))
                if !settings.models.isEmpty {
                    Menu {
                        ForEach(settings.models, id: \.self) { m in Button(m) { settings.currentModel = m } }
                    } label: { Image(systemName: "chevron.up.chevron.down") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        } else if settings.modelChoices.isEmpty {
            TextField(L10n.tr("Model"), text: binding, prompt: Text(L10n.tr("Model name")))
        } else {
            Picker(L10n.tr("Model"), selection: binding) {
                if settings.currentModel.isEmpty { Text(L10n.tr("Choose…")).tag("") }
                ForEach(settings.modelChoices, id: \.self) { name in
                    Text(modelLabel(name)).tag(name)
                }
            }
        }
    }

    private func modelLabel(_ name: String) -> String {
        var parts = [name]
        if settings.isLoaded(name) { parts.append(L10n.tr("loaded")) }
        if ModelTraits.thinks(name) { parts.append(L10n.tr("thinks")) }
        if settings.supportsImages(name) { parts.append(L10n.tr("sees images")) }
        return parts.joined(separator: "  ·  ")
    }

    private static func isBadKey(_ status: SettingsStatus) -> Bool {
        if case .failed(let error) = status, case .badAPIKey = error { return true }
        return false
    }

    @ViewBuilder
    private var statusRow: some View {
        let text = settings.statusText
        // Success is already visible (✓, model row); only problems and progress get a line (U19).
        if !text.isEmpty, settings.statusIcon?.isError != false {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let icon = settings.statusIcon {
                    Image(systemName: icon.name)
                        .foregroundStyle(icon.isError ? Color.orange : Color.secondary)
                }
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

}

/// General tab: everything that isn't the model.
struct GeneralSettingsView: View {
    @State private var settings = SettingsStore.shared
    @State private var tips = TipCenter.shared
    @FocusState private var focusedBudget: String?

    var body: some View {
        Form {
            Section {
                TranslationLanguageRow()
                Picker(L10n.tr("Answers in"), selection: $settings.answerLanguageChoice) {
                    Text(L10n.tr("Automatic")).tag(SettingsStore.AnswerLanguageChoice.automatic)
                    Divider()
                    Text(AppLanguage.chinese.nativeName).tag(SettingsStore.AnswerLanguageChoice.chinese)
                    Text(AppLanguage.english.nativeName).tag(SettingsStore.AnswerLanguageChoice.english)
                }
            }
            ObsidianVaultRow()
            aboutYou
            Section {
                Button(L10n.tr("Restart User Guide")) { HelperModel.shared.startReadingTour() }
                Toggle(L10n.tr("Show tips"), isOn: $tips.isEnabled)
            }
            Section { UpdateRow() }
            Section {
                budgetField(L10n.tr("Characters sent (online models)"), value: $settings.claudeBudget)
                budgetField(L10n.tr("Characters sent (local models)"), value: $settings.localBudget)
            } header: {
                Text(L10n.tr("Advanced"))
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { settings.clampBudgets() }
    }

    /// Reading partner: a short profile, sent as one line with questions when anything is filled in.
    private var aboutYou: some View {
        Section {
            Picker(L10n.tr("English level"), selection: $settings.profile.englishLevel) {
                ForEach(ReaderProfile.EnglishLevel.allCases, id: \.self) { level in
                    Text(Self.levelName(level)).tag(level)
                }
            }
            TextField(L10n.tr("Field"), text: $settings.profile.field, prompt: Text(L10n.tr("e.g. student, teacher, engineer")))
            TextField(L10n.tr("Interests"), text: $settings.profile.interests, prompt: Text(L10n.tr("e.g. history, health, technology")))
        } header: {
            Text(L10n.tr("About You"))
        }
    }

    private static func levelName(_ level: ReaderProfile.EnglishLevel) -> String {
        switch level {
        case .notSet: L10n.tr("Not set")
        case .beginner: L10n.tr("Beginner")
        case .intermediate: L10n.tr("Intermediate")
        case .advanced: L10n.tr("Advanced")
        case .native: L10n.tr("Native")
        }
    }

    /// A number field that looks editable: bordered, right-aligned, 80 pt.
    private func budgetField(_ label: String, value: Binding<Int>) -> some View {
        LabeledContent(label) {
            TextField(label, value: value, format: .number.grouping(.never))
                .labelsHidden()
                .textFieldStyle(.plain) // same look as the other Settings fields; the minimum is enforced on submit
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 80)
                .focused($focusedBudget, equals: label)
                .onSubmit { settings.clampBudgets() }
                // Leaving the field (Tab, a click elsewhere) clamps too, not only Return.
                .onChange(of: focusedBudget) { old, new in if old == label, new != label { settings.clampBudgets() } }
        }
    }
}

/// General → Obsidian vault used by Share → Save to Obsidian Vault: shows it and lets the user forget it.
struct ObsidianVaultRow: View {
    @AppStorage(SharePresenter.vaultKey) private var vault = ""

    var body: some View {
        if !vault.isEmpty {
            Section {
                LabeledContent(L10n.tr("Obsidian vault")) {
                    HStack(spacing: 8) {
                        Text(URL(fileURLWithPath: vault).lastPathComponent).foregroundStyle(.secondary)
                        Button(L10n.tr("Change\u{2026}")) { vault = "" }
                    }
                }
            }
        }
    }
}
