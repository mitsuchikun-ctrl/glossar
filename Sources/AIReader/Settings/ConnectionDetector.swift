import Foundation
import Observation
import ReaderCore

/// What is ready on this Mac: running local model apps (LM Studio, Ollama) and AI bots. Feeds Settings → AI Bot /
/// Local model and the first-launch card. Cheap: a running-app check, two localhost requests, a few file checks.
/// Never contacts anything but localhost, and never switches the connection by itself.
@MainActor @Observable
final class ConnectionDetector {
    static let shared = ConnectionDetector()

    struct LocalFinding: Identifiable, Equatable {
        let kind: ProviderKind
        let state: LocalServerState
        var id: ProviderKind { kind }

        /// The model to use, when the server is running and has one.
        var model: String? {
            if case .running(let model, _) = state { return model }
            return nil
        }
    }

    /// LM Studio, then Ollama.
    private(set) var locals: [LocalFinding] = []
    /// By recipe id.
    private(set) var botStatus: [String: BotStatus] = [:]
    private(set) var hasChecked = false
    private(set) var isChecking = false

    /// Local apps whose server answers with a model to use.
    var readyLocals: [LocalFinding] { locals.filter { $0.model != nil } }
    /// AI bots that are installed, signed in and enabled.
    var readyBots: [ToolRecipe] { ToolRecipeStore.shared.bots.filter { botStatus[$0.id] == .ready } }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let settings = SettingsStore.shared
        let kinds: [ProviderKind] = [.lmStudio, .ollama]
        // URL + running-app flag read here (main actor); the requests run off it.
        let probes = kinds.map { ($0, settings.url(for: $0), SettingsStore.isAppRunning($0)) }
        async let states: [LocalServerState] = withTaskGroup(of: (Int, LocalServerState).self) { group in
            for (index, probe) in probes.enumerated() {
                group.addTask { (index, await ModelDiscovery.detectLocal(probe.0, baseURL: probe.1, appRunning: probe.2)) }
            }
            var out: [(Int, LocalServerState)] = []
            for await item in group { out.append(item) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let store = ToolRecipeStore.shared
        await store.reload()
        var statuses: [String: BotStatus] = [:]
        for bot in store.bots { statuses[bot.id] = await store.status(of: bot) }
        botStatus = statuses
        locals = zip(kinds, await states).map { LocalFinding(kind: $0.0, state: $0.1) }
        hasChecked = true
    }
}
