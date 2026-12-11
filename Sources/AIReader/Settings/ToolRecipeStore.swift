import AppKit
import Foundation
import Observation
import ReaderCore

// SHARED SIGNATURES (Stage 4 Step 0), implementation: Worker 2. Worker 1 reads `bots`, `status(of:)`, `kind(for:)`.

/// Every AI bot the app knows: built-in recipes (Claude Code, Codex, Gemini) plus user-added ones from
/// `ToolRecipe.folder`. Watches the folder so a recipe written by the user's AI agent shows up by itself.
/// Nothing happens at launch (C6): the folder is read and watched from the first `reload()` on.
/// Whether a custom recipe is enabled lives in `RecipeApprovals` (UserDefaults), never in the folder.
@MainActor @Observable
final class ToolRecipeStore {
    static let shared = ToolRecipeStore()

    /// Built-ins first, then custom recipes by name.
    private(set) var bots: [ToolRecipe]

    let folder: URL
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var generation = 0

    init(folder: URL = ToolRecipe.folder) {
        self.folder = folder
        // Until the first reload: the built-ins with their bare program names (no file checks yet).
        bots = SubscriptionTool.allCases.map { $0.builtInRecipe(executable: nil) }
    }

    /// Re-reads the folder (off the main thread) and starts watching it. Await it to read `bots` afterwards.
    func reload() async {
        startWatching()
        generation += 1
        let gen = generation, folder = self.folder
        let found = await Task.detached { ToolRecipeLibrary.builtIns() + ToolRecipeLibrary.load(folder: folder) }.value
        guard gen == generation else { return }
        if found != bots { bots = found }
    }

    /// For callers that don't wait for the result (watcher, app became active).
    func reloadInBackground() {
        Task { await reload() }
    }

    /// Installed / signed in / disabled. Cheap enough for Settings and the first-launch card.
    func status(of recipe: ToolRecipe) async -> BotStatus {
        let status = await Task.detached { ToolRecipeLibrary.status(of: recipe) }.value
        if case .notSignedIn(let hint) = status { return .notSignedIn(hint: L10n.tr(hint)) }
        return status
    }

    /// `.claudeCode` / `.codexCLI` / `.geminiAgy` for built-ins, `.customTool` otherwise.
    func kind(for recipe: ToolRecipe) -> ProviderKind {
        guard recipe.source == .builtIn, let tool = SubscriptionTool(recipeID: recipe.id) else { return .customTool }
        return tool.kind
    }

    /// The recipe for a provider kind (built-ins), or by id (custom).
    func recipe(id: String) -> ToolRecipe? { bots.first { $0.id == id } }

    // MARK: Changing recipes (custom only; built-ins are fixed)

    /// Writes the recipe file and updates `bots` at once. `recipe.enabled` is the user's choice here (this is only
    /// called from the UI): it approves exactly this command, or withdraws the approval. The file's own `enabled`
    /// is never trusted on load.
    func save(_ recipe: ToolRecipe) throws {
        guard recipe.source != .builtIn else { return }
        try ToolRecipeLibrary.save(recipe, in: folder)
        if recipe.enabled { RecipeApprovals.approve(recipe) } else { RecipeApprovals.revoke(id: recipe.id) }
        var list = bots.filter { $0.id != recipe.id }
        let builtIns = list.filter { $0.source == .builtIn }
        let custom = (list.filter { $0.source != .builtIn } + [recipe])
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        list = builtIns + custom
        bots = list
    }

    /// Turns a custom recipe on or off; returns the saved recipe.
    @discardableResult
    func setEnabled(_ enabled: Bool, id: String) throws -> ToolRecipe? {
        guard var recipe = recipe(id: id), recipe.source != .builtIn else { return nil }
        recipe.enabled = enabled
        try save(recipe)
        return recipe
    }

    func delete(id: String) throws {
        guard let recipe = recipe(id: id), recipe.source != .builtIn else { return }
        try ToolRecipeLibrary.delete(id: id, in: folder)
        RecipeApprovals.revoke(id: id)
        bots.removeAll { $0.id == id }
    }

    /// An id for a new recipe that no other recipe uses: "my-tool", "my-tool-2", …
    func freeID(for name: String) -> String {
        let base = RecipeValidation.makeID(from: name)
        let taken = Set(bots.map(\.id))
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    // MARK: Watching

    /// Creates the folder if needed, then reloads when a file in it changes or the app becomes active.
    private func startWatching() {
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadInBackground() }
            }
        }
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The folder itself was moved or deleted: watch it again on the next reload.
                if source.data.contains(.delete) || source.data.contains(.rename) {
                    self.watcher?.cancel()
                    self.watcher = nil
                }
                self.reloadInBackground()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
