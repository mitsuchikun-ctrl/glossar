import Foundation

/// What a server reports it can run.
public struct ModelListing: Sendable, Equatable {
    public var models: [String]
    /// Models currently in memory (LM Studio `state: "loaded"`, Ollama `/api/ps`). Empty when unknown.
    public var loaded: [String]
    /// Models that take images (LM Studio `type: "vlm"`). Empty when the server doesn't say.
    public var vision: Set<String>

    public init(models: [String], loaded: [String] = [], vision: Set<String> = []) {
        self.models = models
        self.loaded = loaded
        self.vision = vision
    }
}

/// Model lists for Settings. LM Studio and Ollama have richer native endpoints than `/v1/models`
/// (which for LM Studio lists everything on disk and says nothing about what is loaded).
public enum ModelDiscovery {
    /// The server root: base URL without its trailing `/v1`.
    static func root(of baseURL: URL) -> URL {
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return baseURL }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path.removeLast(3) }
        parts.path = path
        return parts.url ?? baseURL
    }

    public static func discover(_ config: ProviderConfig, transport: any StreamTransport = URLSessionTransport()) async throws -> ModelListing {
        let model = config.model.isEmpty ? "x" : config.model
        if let tool = SubscriptionTool(kind: config.kind) { return ModelListing(models: tool.suggestedModels) }
        if config.kind == .claude {
            guard let key = config.apiKey, !key.isEmpty else { throw ReaderError.noAPIKey }
            return ModelListing(models: try await ClaudeProvider(model: model, apiKey: key, transport: transport).listModels())
        }
        guard let base = URL(string: config.baseURL), base.scheme != nil, base.host != nil else { throw ReaderError.invalidServerAddress }
        let compatible = OpenAICompatibleProvider(kind: config.kind, baseURL: base, model: model, apiKey: config.apiKey, transport: transport)
        switch config.kind {
        case .lmStudio:
            if let listing = try? await fetch(root(of: base).appendingPathComponent("api/v0/models"), kind: .lmStudio, transport: transport,
                                             parse: parseLMStudioV0), !listing.models.isEmpty {
                return listing
            }
            return ModelListing(models: try await compatible.listModels())
        case .ollama:
            let tags = try await fetch(root(of: base).appendingPathComponent("api/tags"), kind: .ollama, transport: transport, parse: parseOllamaTags)
            // `/api/ps` is best effort: older servers may not have it.
            let loaded = (try? await fetch(root(of: base).appendingPathComponent("api/ps"), kind: .ollama, transport: transport, parse: parseOllamaTags))?.models ?? []
            return ModelListing(models: tags.models, loaded: loaded)
        default:
            return ModelListing(models: try await compatible.listModels())
        }
    }

    /// Settings → Local model and the first-launch card: is this local app's server answering, and with which
    /// model? Only localhost is contacted (the stored server address of a local provider).
    public static func detectLocal(_ kind: ProviderKind, baseURL: String, appRunning: Bool,
                                   transport: any StreamTransport = URLSessionTransport()) async -> LocalServerState {
        guard kind.isLocal else { return .notRunning }
        let address = baseURL.isEmpty ? kind.defaultBaseURL : baseURL
        // A saved LAN or remote address is never probed in the background (C14): only this Mac.
        guard isLoopback(address) else { return .notRunning }
        let config = ProviderConfig(kind: kind, model: "", baseURL: address)
        do {
            let listing = try await discover(config, transport: transport)
            return .running(model: preferredModel(in: listing, current: nil), listing: listing)
        } catch {
            return appRunning ? .serverOff : .notRunning
        }
    }

    /// True for an address on this Mac: `localhost`, `127.0.0.1` (any 127.x) or `::1`.
    public static func isLoopback(_ address: String) -> Bool {
        guard let host = URL(string: address)?.host(percentEncoded: false)?.lowercased() else { return false }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "localhost" || bare.hasSuffix(".localhost") || bare == "::1" || bare.hasPrefix("127.")
    }

    /// The model to use: the current one if it is in memory (or nothing is), else the first loaded one, else
    /// the first on disk. A loaded model wins over downloaded-but-unloaded ones.
    public static func preferredModel(in listing: ModelListing, current: String?) -> String? {
        if let current, !current.isEmpty, listing.models.contains(current),
           listing.loaded.isEmpty || listing.loaded.contains(current) {
            return current
        }
        return listing.loaded.first ?? listing.models.first
    }

    private static func fetch(_ url: URL, kind: ProviderKind, transport: any StreamTransport,
                              parse: (Data) -> ModelListing) async throws -> ModelListing {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        do {
            let (status, body) = try await transport.data(request)
            guard (200..<300).contains(status) else {
                throw OpenAICompatibleProvider.mapHTTP(status: status, body: String(decoding: body, as: UTF8.self), model: "", kind: kind)
            }
            return parse(body)
        } catch {
            throw ProviderHTTP.mapTransport(error, kind: kind)
        }
    }

    /// LM Studio `/api/v0/models`: `{"data":[{"id","type":"llm"|"vlm"|"embeddings","state":"loaded"|"not-loaded"}]}`.
    /// Embedding models can't chat, so they are left out.
    public static func parseLMStudioV0(_ body: Data) -> ModelListing {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return ModelListing(models: []) }
        var models: [String] = [], loaded: [String] = [], vision: Set<String> = []
        for item in data {
            guard let id = item["id"] as? String else { continue }
            if let type = item["type"] as? String, type.hasPrefix("embed") { continue }
            models.append(id)
            if item["type"] as? String == "vlm" { vision.insert(id) }
            if item["state"] as? String == "loaded" { loaded.append(id) }
        }
        return ModelListing(models: models.sorted(), loaded: loaded.sorted(), vision: vision)
    }

    /// Ollama `/api/tags` and `/api/ps`: `{"models":[{"name":"qwen3:8b", …}]}`.
    public static func parseOllamaTags(_ body: Data) -> ModelListing {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let items = json["models"] as? [[String: Any]] else { return ModelListing(models: []) }
        let names = items.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
        return ModelListing(models: names.sorted())
    }
}

/// What Settings → Local model found for one local app.
public enum LocalServerState: Sendable, Equatable {
    /// The server answers. `model` is the one to use (nil: no models downloaded).
    case running(model: String?, listing: ModelListing)
    /// The app is open but its server is off.
    case serverOff
    case notRunning

    public var isRunning: Bool { if case .running = self { true } else { false } }
}
