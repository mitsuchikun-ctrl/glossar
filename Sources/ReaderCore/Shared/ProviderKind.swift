import Foundation

// SHARED, FROZEN (Stage 2 Step 0). Contract: specs/stage2-interfaces.md §2. The preset *data* lives in
// Providers/ProviderCatalog.swift (Worker A).

/// Every provider the user can pick. Raw values are stored in UserDefaults: never rename one.
public enum ProviderKind: String, Sendable, CaseIterable, Identifiable {
    case claude
    case openAI, gemini, openRouter
    case deepSeek, qwen, kimi, glm, doubao
    case custom
    case lmStudio, ollama
    /// Subscription tools on this Mac, run as subprocesses (SubscriptionProvider). No API key.
    case claudeCode, codexCLI, geminiAgy
    /// A user-added command-line AI tool, run from a `ToolRecipe` (Stage 4). Which recipe: `ProviderConfig.recipe`.
    case customTool

    public var id: String { rawValue }
    public var preset: ProviderPreset { ProviderCatalog.preset(for: self) }
    /// Brand name; not translated.
    public var displayName: String { preset.displayName }
    public var isLocal: Bool { preset.group == .local }
    public var isSubscription: Bool { preset.group == .subscription }
    public var defaultBaseURL: String { preset.defaultBaseURL }

    /// The English "not signed in" line for a subscription tool (the app shows its translation).
    public var signInHint: String {
        switch self {
        case .claudeCode: "Claude Code isn't signed in. Open Terminal and run `claude` once."
        case .codexCLI: "Codex isn't signed in. Open the ChatGPT app, sign in, then try again."
        default: "Gemini isn't signed in. Open the Gemini app, sign in, then try again."
        }
    }

    public static let claudeDefaultModel = "claude-sonnet-5-5"

    /// Settings shows three choices, never a list of company names (IDEAS §5 "Connecting a model").
    public var connectionType: ConnectionType {
        if isLocal { return .local }
        if isSubscription { return .aiBot }
        return .api
    }
}

/// The three ways to connect a model (owner decision 2026-12-10).
public enum ConnectionType: String, Sendable, CaseIterable, Identifiable {
    case api, aiBot, local
    public var id: String { rawValue }
}

public enum ProviderAPI: Sendable, Equatable {
    /// Anthropic Messages API (ClaudeProvider).
    case anthropic
    /// `/chat/completions` (OpenAICompatibleProvider): every other provider, incl. Gemini, LM Studio, Ollama.
    case openAICompatible
    /// A CLI run as a subprocess (SubscriptionProvider).
    case subprocess
}

/// Section in the Settings provider picker.
public enum ProviderGroup: Sendable, Equatable {
    case international, chinese, custom, local, subscription
}

public struct ProviderPreset: Sendable, Equatable, Identifiable {
    public var kind: ProviderKind
    public var displayName: String
    public var group: ProviderGroup
    public var api: ProviderAPI
    /// Empty for `.custom` (the user types it).
    public var defaultBaseURL: String
    /// "Get API key ↗" target; nil for local and custom.
    public var keyPageURL: URL?
    /// First entry is the default; the live model list replaces these once a key works.
    public var suggestedModels: [String]
    public var needsAPIKey: Bool
    /// Keychain account for this provider's key (one key per provider).
    public var keychainAccount: String

    public var id: ProviderKind { kind }

    public init(kind: ProviderKind, displayName: String, group: ProviderGroup, api: ProviderAPI,
                defaultBaseURL: String, keyPageURL: URL?, suggestedModels: [String], needsAPIKey: Bool,
                keychainAccount: String) {
        self.kind = kind
        self.displayName = displayName
        self.group = group
        self.api = api
        self.defaultBaseURL = defaultBaseURL
        self.keyPageURL = keyPageURL
        self.suggestedModels = suggestedModels
        self.needsAPIKey = needsAPIKey
        self.keychainAccount = keychainAccount
    }
}
