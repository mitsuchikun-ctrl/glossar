import Foundation

public struct ProviderConfig: Sendable, Equatable {
    public var kind: ProviderKind
    public var model: String
    public var baseURL: String
    public var apiKey: String?
    /// The enabled recipe when `kind == .customTool`.
    public var recipe: ToolRecipe?

    public init(kind: ProviderKind, model: String, baseURL: String, apiKey: String? = nil, recipe: ToolRecipe? = nil) {
        self.kind = kind
        self.model = model
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.recipe = recipe
    }

    public func makeProvider(transport: any StreamTransport = URLSessionTransport()) throws -> any ModelProvider {
        switch kind {
        case .claude:
            guard let key = apiKey, !key.isEmpty else { throw ReaderError.noAPIKey }
            return ClaudeProvider(model: model.isEmpty ? ProviderKind.claudeDefaultModel : model,
                                  apiKey: key, transport: transport)
        case .claudeCode, .codexCLI, .geminiAgy:
            guard let tool = SubscriptionTool(kind: kind), let exe = tool.locate() else { throw ReaderError.toolNotInstalled(kind) }
            return SubscriptionProvider(tool: tool, model: model, executable: exe)
        case .customTool:
            guard let recipe, recipe.enabled else { throw ReaderError.toolNotInstalled(kind, name: self.recipe?.name) }
            return try ToolRecipeRunner.makeProvider(recipe: recipe, model: model)
        default:
            if kind.preset.needsAPIKey, (apiKey ?? "").isEmpty { throw ReaderError.noAPIKey }
            guard !model.isEmpty else { throw ReaderError.noModelChosen }
            guard let url = URL(string: baseURL), url.scheme != nil else { throw ReaderError.invalidServerAddress }
            return OpenAICompatibleProvider(kind: kind, baseURL: url, model: model, apiKey: apiKey, transport: transport)
        }
    }
}
