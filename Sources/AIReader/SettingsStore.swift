import AppKit
import Foundation
import Observation
import ReaderCore

/// What ChatSession needs to ask.
struct ProviderSetup {
    let provider: any ModelProvider
    /// Characters for the ContextBuilder.
    let budget: Int
    let rules: AnswerRuleStyle
    /// The chosen model can see images (filled from `ImageCapability`). False → Box and ask
    /// sends only the text inside the box, with the fallback note.
    var supportsImages = false
}

/// The one line under the model picker. Kept as data so it re-translates when the language changes.
enum SettingsStatus: Equatable {
    case idle
    case connecting
    case connected(count: Int)
    case needsKey
    case noModels(ProviderKind)
    /// The local app is open but its server is off (LM Studio: Developer tab → Start server).
    case localServerOff(ProviderKind)
    case localNotRunning(ProviderKind)
    case keySaved, keyRemoved, keychainFailed
    /// Subscription tool: found on this Mac / not found.
    case toolFound
    case toolMissing(ProviderKind)
    /// The AI bot in use (a recipe) was deleted or its file is gone; carries the bot's name.
    case botMissing(String)
    case failed(ReaderError)
}

/// Global (not per-document) model settings. API keys are not here: they live in the Keychain, one per provider.
@Observable
final class SettingsStore {
    static let shared = SettingsStore()

    /// Smallest "Characters sent" budget the context builder is given.
    nonisolated static let minimumBudget = 2_000

    private let defaults = UserDefaults.standard

    /// Every settings write goes through here: a demo run (`--demo`, `--demo-helper`) never changes the user's
    /// real settings, whatever is clicked.
    private func persist(_ value: Any?, forKey key: String) {
        guard !LaunchOptions.isDemo else { return }
        defaults.set(value, forKey: key)
    }
    private let keychain = KeychainStore()

    var provider: ProviderKind {
        didSet {
            persist(provider.rawValue, forKey: "provider")
            resetLoadedModels()
        }
    }
    /// The custom AI bot in use when `provider == .customTool` (a `ToolRecipe.id`).
    private(set) var customToolRecipeID: String? {
        didSet { persist(customToolRecipeID, forKey: "customToolRecipe") }
    }
    /// Which language answers, Explain and summaries are written in. Automatic = the interface language (the Mac's).
    enum AnswerLanguageChoice: String, CaseIterable, Identifiable {
        case automatic, chinese, english
        var id: String { rawValue }
    }
    private static let answerLanguageKey = "answerLanguageChoice"
    /// Automatic (follows the Mac) by default (U3b, owner decision 2026-12-11).
    var answerLanguageChoice: AnswerLanguageChoice = .automatic {
        didSet { if !LaunchOptions.isDemo { persist(answerLanguageChoice.rawValue, forKey: Self.answerLanguageKey) } }
    }
    /// The language answers are written in (call sites keep this name). The interface itself always follows the Mac.
    var appLanguage: AppLanguage {
        switch answerLanguageChoice {
        case .automatic: AppLanguage.current
        case .chinese: .chinese
        case .english: .english
        }
    }
    var claudeBudget: Int { didSet { persist(claudeBudget, forKey: "claudeBudget") } }
    var localBudget: Int { didSet { persist(localBudget, forKey: "localBudget") } }

    // MARK: AI Bot list: only the bots this user added, plus the one in use

    private static let addedBotsKey = "addedBots"
    private static let customBotsMigratedKey = "addedBots.customMigrated"
    /// Recipe ids the user added (a built-in's id is `SubscriptionTool.recipeID`). Settings → AI Bot lists only these.
    private(set) var addedBotIDs: [String] = [] {
        didSet { if !LaunchOptions.isDemo { persist(addedBotIDs, forKey: Self.addedBotsKey) } }
    }

    private var modelByProvider: [String: String]
    private var urlByProvider: [String: String]
    /// Whether a key is stored per provider. Cached so launch never has to read the Keychain.
    private var keySavedFlags: [String: Bool]

    /// Live model list from the server (empty until it answers).
    private(set) var models: [String] = []
    /// Models currently in memory on a local server.
    private(set) var loadedModels: [String] = []
    /// LM Studio models that take images (`type: "vlm"`), cached from the last discovery of the selected local
    /// provider. Nil = not fetched yet (then only name lists decide).
    private(set) var visionModels: Set<String>?
    private(set) var status: SettingsStatus = .idle
    private(set) var isBusy = false
    private var generation = 0

    private init() {
        let d = UserDefaults.standard
        provider = ProviderKind(rawValue: d.string(forKey: "provider") ?? "") ?? .claude
        customToolRecipeID = d.string(forKey: "customToolRecipe")
        d.removeObject(forKey: "appLanguage") // old Language setting, now follows the Mac
        claudeBudget = d.object(forKey: "claudeBudget") as? Int ?? ContextBuilder.claudeBudget
        localBudget = d.object(forKey: "localBudget") as? Int ?? ContextBuilder.localBudget
        var models: [String: String] = [:], urls: [String: String] = [:], saved: [String: Bool] = [:]
        for kind in ProviderKind.allCases {
            if let m = d.string(forKey: "model.\(kind.rawValue)") { models[kind.rawValue] = m }
            if let u = d.string(forKey: "url.\(kind.rawValue)") { urls[kind.rawValue] = u }
            if d.object(forKey: "keySaved.\(kind.rawValue)") != nil { saved[kind.rawValue] = d.bool(forKey: "keySaved.\(kind.rawValue)") }
        }
        // Core settings.
        if models["claude"] == nil, let old = d.string(forKey: "claudeModel") { models["claude"] = old }
        if models["lmStudio"] == nil, let old = d.string(forKey: "lmStudioModel") { models["lmStudio"] = old }
        if models["ollama"] == nil, let old = d.string(forKey: "ollamaModel") { models["ollama"] = old }
        if urls["lmStudio"] == nil, let old = d.string(forKey: "lmStudioURL") { urls["lmStudio"] = old }
        if urls["ollama"] == nil, let old = d.string(forKey: "ollamaURL") { urls["ollama"] = old }
        if saved["claude"] == nil { saved["claude"] = d.bool(forKey: "claudeKeySaved") }
        modelByProvider = models
        urlByProvider = urls
        keySavedFlags = saved
        // first run of this version. The bot in use today counts as added; nothing else is listed.
        if !LaunchOptions.isDemo {
            if let saved = d.stringArray(forKey: Self.addedBotsKey) {
                addedBotIDs = saved
            } else if let tool = SubscriptionTool(kind: provider) {
                addedBotIDs = [tool.recipeID]
            } else if provider == .customTool, let id = customToolRecipeID {
                addedBotIDs = [id]
            } else {
                addedBotIDs = []
            }
        }
        // Reading partner (not read or written in --demo, which keeps everything in memory).
        if !LaunchOptions.isDemo {
            answerLanguageChoice = AnswerLanguageChoice(rawValue: d.string(forKey: Self.answerLanguageKey) ?? "") ?? .automatic
            roleID = d.string(forKey: Self.roleKey) ?? PartnerRole.partner.id
            customRoles = Self.decode([PartnerRole].self, d.data(forKey: Self.customRolesKey)) ?? []
            profile = Self.decode(ReaderProfile.self, d.data(forKey: Self.profileKey)) ?? ReaderProfile()
        }
    }

    // MARK: Reading partner: role and profile, global

    private static let roleKey = "partner.role"
    private static let customRolesKey = "partner.customRoles"
    private static let profileKey = "partner.profile"

    /// The chosen role (a built-in id or a custom role's id).
    var roleID: String = PartnerRole.partner.id {
        didSet { if !LaunchOptions.isDemo { persist(roleID, forKey: Self.roleKey) } }
    }
    private(set) var customRoles: [PartnerRole] = [] {
        didSet { store(customRoles, key: Self.customRolesKey) }
    }
    /// Settings → General → About You.
    var profile = ReaderProfile() {
        didSet { if profile != oldValue { store(profile, key: Self.profileKey) } }
    }

    /// The role in use; falls back to the default when a custom role was deleted.
    var role: PartnerRole {
        PartnerRole.builtIns.first { $0.id == roleID } ?? customRoles.first { $0.id == roleID } ?? .partner
    }

    /// Adds or replaces a custom role (by id) and selects it.
    func saveCustomRole(_ role: PartnerRole) {
        var clean = role
        clean.name = PartnerRole.oneLine(role.name, cap: PartnerRole.nameCap)
        clean.instruction = PartnerRole.oneLine(role.instruction, cap: PartnerRole.instructionCap)
        guard !clean.name.isEmpty, !clean.isBuiltIn else { return }
        if let i = customRoles.firstIndex(where: { $0.id == clean.id }) { customRoles[i] = clean } else { customRoles.append(clean) }
        roleID = clean.id
    }

    func deleteCustomRole(id: String) {
        customRoles.removeAll { $0.id == id }
        if roleID == id { roleID = PartnerRole.partner.id }
    }

    private func store(_ value: some Encodable, key: String) {
        guard !LaunchOptions.isDemo, let data = try? JSONEncoder().encode(value) else { return }
        persist(data, forKey: key)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    // MARK: Current provider

    var preset: ProviderPreset { provider.preset }

    /// Empty for an AI bot means "Automatic" (the bot picks; see SubscriptionProvider / ToolRecipeRunner).
    var currentModel: String {
        get { model(for: provider) }
        set {
            let key = modelKey(for: provider)
            modelByProvider[key] = newValue
            persist(newValue, forKey: "model.\(key)")
        }
    }

    /// Custom bots remember their model per recipe.
    private func modelKey(for kind: ProviderKind) -> String {
        if kind == .customTool, let id = customToolRecipeID { return "customTool.\(id)" }
        return kind.rawValue
    }

    private func model(for kind: ProviderKind) -> String {
        let key = modelKey(for: kind)
        if let stored = modelByProvider[key] ?? defaults.string(forKey: "model.\(key)"), !stored.isEmpty { return stored }
        if kind.isLocal || kind == .custom || kind.connectionType == .aiBot { return "" }
        return kind.preset.suggestedModels.first ?? ""
    }

    var currentURL: String {
        get { urlByProvider[provider.rawValue] ?? provider.defaultBaseURL }
        set {
            urlByProvider[provider.rawValue] = newValue
            persist(newValue, forKey: "url.\(provider.rawValue)")
        }
    }

    var keySaved: Bool { hasSavedKey(provider) }

    func hasSavedKey(_ kind: ProviderKind) -> Bool { keySavedFlags[kind.rawValue] ?? false }

    /// API services with a key in the Keychain (the Settings service menu lists only these: results, not a catalog).
    var servicesWithKeys: [ProviderKind] {
        ProviderKind.allCases.filter { $0.connectionType == .api && hasSavedKey($0) }
    }

    /// The stored server address of any provider (local detection uses it).
    func url(for kind: ProviderKind) -> String {
        let stored = urlByProvider[kind.rawValue] ?? ""
        return stored.isEmpty ? kind.defaultBaseURL : stored
    }

    private func setKeySaved(_ saved: Bool, for kind: ProviderKind) {
        keySavedFlags[kind.rawValue] = saved
        persist(saved, forKey: "keySaved.\(kind.rawValue)")
    }

    /// What the picker offers: the live list, else the preset's suggestions; always including the current choice.
    var modelChoices: [String] {
        var list = models.isEmpty ? preset.suggestedModels : models
        let current = currentModel
        if !current.isEmpty && !list.contains(current) { list.insert(current, at: 0) }
        return list
    }

    var currentBudget: Int { max(Self.minimumBudget, provider.isLocal ? localBudget : claudeBudget) }

    /// Clamps both budgets to the minimum (called when editing ends, not on every keystroke).
    func clampBudgets() {
        if claudeBudget < Self.minimumBudget { claudeBudget = Self.minimumBudget }
        if localBudget < Self.minimumBudget { localBudget = Self.minimumBudget }
    }

    /// False shows "Choose a model to start." in the sidebar.
    var isConfigured: Bool {
        if LaunchOptions.isDemo { return true }
        if provider == .customTool { return customToolRecipeID != nil }
        if provider.connectionType == .aiBot { return true }
        if preset.needsAPIKey && !keySaved { return false }
        if provider == .custom && currentURL.isEmpty { return false }
        return !currentModel.isEmpty
    }

    var modelLabel: String {
        if LaunchOptions.isDemo { return "Demo" }
        if !currentModel.isEmpty { return currentModel }
        if provider == .customTool, let recipe = customRecipe { return recipe.name }
        return provider.displayName
    }

    /// The enabled custom bot, if `provider == .customTool`.
    var customRecipe: ToolRecipe? {
        customToolRecipeID.flatMap { ToolRecipeStore.shared.recipe(id: $0) }
    }

    /// The name to show for a custom bot whose recipe is gone: its id, as words ("grok-2" -> "Grok 2").
    private var missingBotName: String {
        guard let id = customToolRecipeID, !id.isEmpty else { return L10n.tr("This AI bot") }
        return id.replacingOccurrences(of: "-", with: " ").capitalized
    }

    // MARK: Choosing a connection (always the user's click; never switched silently)

    /// Uses an AI bot: a built-in maps to its provider kind, a custom recipe to `.customTool`.
    func useBot(_ recipe: ToolRecipe) {
        let kind = ToolRecipeStore.shared.kind(for: recipe)
        customToolRecipeID = kind == .customTool ? recipe.id : customToolRecipeID
        addBot(recipe.id)
        provider = kind
        HelperModel.shared.notify(.aiConnected)
    }

    /// Adds a bot to Settings → AI Bot.
    func addBot(_ id: String) {
        if !addedBotIDs.contains(id) { addedBotIDs.append(id) }
    }

    /// Takes a bot off the list (its recipe and sign-in stay as they are).
    func removeBot(_ id: String) {
        addedBotIDs.removeAll { $0 == id }
    }

    /// The bots Settings lists: the ones added, plus the one in use.
    func shownBots(_ all: [ToolRecipe]) -> [ToolRecipe] {
        all.filter { addedBotIDs.contains($0.id) || isUsing($0) }
    }

    /// Once: custom bots the user had already enabled before this version count as added.
    func migrateEnabledCustomBots(_ all: [ToolRecipe]) {
        guard !LaunchOptions.isDemo, !defaults.bool(forKey: Self.customBotsMigratedKey), !all.isEmpty else { return }
        for recipe in all where recipe.source != .builtIn && recipe.enabled { addBot(recipe.id) }
        persist(true, forKey: Self.customBotsMigratedKey)
    }

    /// Whether this bot is the one in use.
    func isUsing(_ recipe: ToolRecipe) -> Bool {
        let kind = ToolRecipeStore.shared.kind(for: recipe)
        return provider == kind && (kind != .customTool || customToolRecipeID == recipe.id)
    }

    /// Uses a local app, with its loaded model when one was found.
    func useLocal(_ kind: ProviderKind, model: String?) {
        provider = kind
        if let model, !model.isEmpty { currentModel = model }
        HelperModel.shared.notify(.aiConnected)
    }

    /// Settings opens on this choice once (set by the first-launch card's "Add an API key…").
    var requestedConnection: ConnectionType?

    /// [Open API settings] in Add AI Bot: Settings switches to API with this server address filled in (the user pastes
    /// their key there). Nothing is saved in a demo run (`persist` is guarded).
    func openAPI(prefilledBaseURL: URL?) {
        if let address = prefilledBaseURL?.absoluteString { setCustomServer(address) }
        requestedConnection = .api
    }

    /// Server address field in the API section: a non-empty address uses `.custom`; clearing it goes back to a
    /// service with a saved key.
    func setCustomServer(_ address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            urlByProvider[ProviderKind.custom.rawValue] = ""
            persist("", forKey: "url.custom")
            if provider == .custom { provider = servicesWithKeys.first { $0 != .custom } ?? .claude }
        } else {
            urlByProvider[ProviderKind.custom.rawValue] = trimmed
            persist(trimmed, forKey: "url.custom")
            if provider != .custom { provider = .custom }
        }
    }

    var customServer: String { urlByProvider[ProviderKind.custom.rawValue] ?? "" }

    /// Switches to an API service whose key is already saved.
    func useService(_ kind: ProviderKind) {
        provider = kind
    }

    // MARK: Provider creation

    func makeProvider() async throws -> ProviderSetup {
        if LaunchOptions.isDemo {
            return ProviderSetup(provider: DemoProvider(), budget: ContextBuilder.localBudget, rules: .full, supportsImages: true)
        }
        let config = await currentConfig()
        let kind = provider
        // LM Studio says which models are vision models; ask once (only for the selected local provider, when a
        // question is sent, never at launch) and keep the answer.
        if kind == .lmStudio, visionModels == nil,
           let listing = try? await ModelDiscovery.discover(config), kind == provider {
            visionModels = listing.vision
        }
        return ProviderSetup(provider: try config.makeProvider(), budget: currentBudget,
                             rules: provider.isLocal ? .short : .full,
                             supportsImages: supportsImages(config.model))
    }

    /// Whether `model` on the current provider can see images.
    func supportsImages(_ model: String) -> Bool {
        ImageCapability.supportsImages(kind: provider, model: model, lmStudioVisionModels: visionModels)
    }

    private func currentConfig() async -> ProviderConfig {
        let kind = provider
        // The recipe list may not be read yet when the first question is sent (never in a view update).
        if kind == .customTool, customRecipe == nil { await ToolRecipeStore.shared.reload() }
        var key: String?
        if keySaved {
            let store = keychain, account = kind.preset.keychainAccount
            // Keychain calls can block, so never on the main thread.
            key = await Task.detached { store.read(account: account) }.value
        }
        return ProviderConfig(kind: kind, model: currentModel, baseURL: currentURL.isEmpty ? provider.defaultBaseURL : currentURL, apiKey: key,
                              recipe: kind == .customTool ? customRecipe : nil)
    }

    // MARK: Key

    /// Saves the key for `kind` (the service the key was recognised as, or the one the user picked) and uses it.
    func saveKey(_ key: String, for kind: ProviderKind) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if provider != kind { provider = kind }
        let store = keychain, account = kind.preset.keychainAccount
        // A demo run never touches the real Keychain.
        let ok = LaunchOptions.isDemo ? true : await Task.detached { (try? store.write(trimmed, account: account)) != nil }.value
        guard ok else { status = .keychainFailed; return }
        setKeySaved(true, for: kind)
        status = .keySaved
        if kind == provider { await loadModels() }
        if isConfigured { HelperModel.shared.notify(.aiConnected) }
    }

    func removeKey() async {
        let kind = provider, store = keychain, account = kind.preset.keychainAccount
        if !LaunchOptions.isDemo { await Task.detached { store.delete(account: account) }.value }
        setKeySaved(false, for: kind)
        if kind == provider {
            models = []
            loadedModels = []
            status = .keyRemoved
        }
    }

    // MARK: Models / connection (Settings only, automatic: on open, on provider change, after saving a key)

    /// Loads the server's model list. Newer calls win: a slow answer for an old provider is dropped.
    func loadModels() async {
        generation += 1
        let gen = generation
        let kind = provider
        if kind == .customTool {
            let recipe = customRecipe
            guard gen == generation else { return }
            models = recipe?.models ?? []
            loadedModels = []
            status = recipe == nil ? .botMissing(missingBotName) : .idle
            return
        }
        if let tool = SubscriptionTool(kind: kind) {
            // No key, no server: just check the tool exists. The model list is the fixed one for the plan.
            let found = await Task.detached { tool.locate() != nil }.value
            guard gen == generation else { return }
            models = tool.suggestedModels
            loadedModels = []
            status = found ? .toolFound : .toolMissing(kind)
            return
        }
        let config = await currentConfig()
        guard gen == generation else { return }
        if (preset.needsAPIKey && config.apiKey == nil) || (kind == .custom && currentURL.isEmpty) {
            models = []
            loadedModels = []
            status = preset.needsAPIKey ? .needsKey : .idle
            return
        }
        isBusy = true
        status = .connecting
        defer { if gen == generation { isBusy = false } }
        do {
            let listing = try await ModelDiscovery.discover(config)
            guard gen == generation else { return }
            models = listing.models
            loadedModels = listing.loaded
            visionModels = kind == .lmStudio ? listing.vision : nil
            if listing.models.isEmpty {
                status = kind.isLocal ? .noModels(kind) : .connected(count: 0)
            } else {
                status = .connected(count: listing.models.count)
                preselect(listing, kind: kind)
            }
        } catch is CancellationError {
            if gen == generation { status = .idle }
        } catch {
            guard gen == generation else { return }
            models = []
            loadedModels = []
            if case ReaderError.serverNotRunning = error, kind.isLocal {
                status = Self.isAppRunning(kind) ? .localServerOff(kind) : .localNotRunning(kind)
            } else {
                status = .failed(error as? ReaderError ?? .other(error.localizedDescription))
            }
        }
    }

    /// Picks a sensible model after a list arrives.
    private func preselect(_ listing: ModelListing, kind: ProviderKind) {
        let current = currentModel
        if kind.isLocal {
            // Prefer what is already in memory: LM Studio / Ollama answer fastest with it.
            let loaded = listing.loaded
            if !listing.models.contains(current) || (!loaded.isEmpty && !loaded.contains(current)) {
                if let pick = loaded.first ?? listing.models.first { currentModel = pick }
            }
        } else if kind != .custom, current.isEmpty, let first = listing.models.first {
            currentModel = first
        }
    }

    static func isAppRunning(_ kind: ProviderKind) -> Bool {
        guard let id = ProviderCatalog.localAppBundleID(for: kind) else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    private func resetLoadedModels() {
        models = []
        loadedModels = []
        visionModels = nil
        status = .idle
        isBusy = false
        generation += 1
    }

    func isLoaded(_ model: String) -> Bool { loadedModels.contains(model) }

    /// SF Symbol + isError for the status line; nil when there is nothing to flag.
    var statusIcon: (name: String, isError: Bool)? {
        switch status {
        case .connected, .keySaved, .keyRemoved: ("checkmark.circle", false)
        case .toolFound: ("checkmark.circle", false)
        case .noModels, .localServerOff, .localNotRunning, .keychainFailed, .failed, .toolMissing, .botMissing: ("exclamationmark.triangle", true)
        default: nil
        }
    }

    var statusText: String {
        switch status {
        case .idle: ""
        case .connecting: L10n.tr("Connecting…")
        case .connected(let n):
            switch n {
            case 0: L10n.tr("Connected, but no models were returned.")
            case 1: L10n.tr("Connected. 1 model available.")
            default: L10n.tr("Connected. %d models available.", n)
            }
        case .needsKey: L10n.tr("Add an API key to see the model list.")
        case .noModels(let kind): L10n.tr("Connected, but no models found. Download or load one in %@.", kind.displayName)
        case .localServerOff(let kind): L10n.tr("%@ is open, but its server is off. Start the server there.", kind.displayName)
        case .localNotRunning(let kind): L10n.tr("%@ isn't running. Open it and start the server.", kind.displayName)
        case .keySaved: L10n.tr("API key saved in Keychain.")
        case .keyRemoved: L10n.tr("API key removed.")
        case .keychainFailed: L10n.tr("Couldn't save the key in Keychain.")
        case .toolFound: L10n.tr("Found on this Mac. Uses your own subscription.")
        case .toolMissing(let kind): L10n.tr("%@ isn't installed on this Mac.", kind.displayName)
        case .botMissing(let name): L10n.tr("%@ isn't on this Mac anymore.", name)
        case .failed(let error): error.localizedMessage
        }
    }
}
