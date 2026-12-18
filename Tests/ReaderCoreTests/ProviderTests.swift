import Foundation
import Security
import Testing
@testable import ReaderCore

// Fixtures are written in the documented wire formats of each API. They were not recorded from live
// servers (no network access during the build).
func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// Replays fixture lines the way URLSession's `lines` delivers them (blank lines dropped).
struct FakeTransport: StreamTransport {
    var status = 200
    var body = ""
    var failure: URLError?

    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        if let failure { throw failure }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return (status, AsyncThrowingStream { c in lines.forEach { c.yield($0) }; c.finish() })
    }
    func data(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        if let failure { throw failure }
        return (status, Data(body.utf8))
    }
}

func collect(_ s: AsyncThrowingStream<StreamEvent, any Error>) async throws -> String {
    var out = ""
    for try await e in s { if case .text(let c) = e { out += c } }
    return out
}

func collectEvents(_ s: AsyncThrowingStream<StreamEvent, any Error>) async throws -> [StreamEvent] {
    var out: [StreamEvent] = []
    for try await e in s { out.append(e) }
    return out
}

/// Answers by URL path; records the requests it saw.
final class RoutedTransport: StreamTransport, @unchecked Sendable {
    // Safe: all access goes through the lock.
    private let lock = NSLock()
    private var seen: [URLRequest] = []
    let routes: [String: (status: Int, body: String)]
    var failure: URLError?
    init(_ routes: [String: (status: Int, body: String)], failure: URLError? = nil) {
        self.routes = routes
        self.failure = failure
    }
    var requests: [URLRequest] { lock.withLock { seen } }
    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        throw URLError(.unsupportedURL)
    }
    func data(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        lock.withLock { seen.append(request) }
        if let failure { throw failure }
        guard let route = routes[request.url?.path ?? ""] else { return (404, Data("{}".utf8)) }
        return (route.status, Data(route.body.utf8))
    }
}

func jsonBody(_ r: URLRequest) throws -> [String: Any] {
    let data = try #require(r.httpBody)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

let sampleRequest = ModelRequest(system: "sys", turns: [ChatTurn(role: .user, text: "hi")], kind: .ask, question: "hi", quote: nil)

@Suite struct SSETests {
    @Test func parsesEventsAndSkipsComments() {
        var p = SSEParser()
        #expect(p.feed(line: ": keepalive") == nil)
        #expect(p.feed(line: "event: ping") == nil)
        #expect(p.feed(line: "data: {\"a\":1}") == SSEEvent(name: "ping", data: "{\"a\":1}"))
        #expect(p.feed(line: "data: [DONE]") == SSEEvent(name: nil, data: "[DONE]"))
    }
}

@Suite struct ClaudeProviderTests {
    @Test func streamsTextFromFixture() async throws {
        let p = ClaudeProvider(model: "claude-sonnet-5-5", apiKey: "k", transport: FakeTransport(body: try fixture("claude_stream.sse")))
        #expect(try await collect(p.stream(sampleRequest)) == "LFP is cheaper.")
    }

    @Test func overloadedEventMapsToError() async throws {
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(body: try fixture("claude_error_overloaded.sse")))
        await #expect(throws: ReaderError.overloaded) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func httpStatusesMap() {
        #expect(ClaudeProvider.mapHTTP(status: 401, body: "", model: "m") == .badAPIKey)
        #expect(ClaudeProvider.mapHTTP(status: 429, body: "", model: "m") == .rateLimited)
        #expect(ClaudeProvider.mapHTTP(status: 529, body: "", model: "m") == .overloaded)
        #expect(ClaudeProvider.mapHTTP(status: 400, body: "{\"error\":{\"message\":\"prompt is too long: 250000 tokens\"}}", model: "m") == .contextTooLong)
        #expect(ClaudeProvider.mapHTTP(status: 404, body: "", model: "x") == .modelNotLoaded("x", .claude))
    }

    @Test func httpErrorBodyIsReadAndMapped() async {
        let p = ClaudeProvider(model: "m", apiKey: "bad", transport: FakeTransport(status: 401, body: "{\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"invalid x-api-key\"}}"))
        await #expect(throws: ReaderError.badAPIKey) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func offlineMapsToNoNetwork() async {
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(failure: URLError(.notConnectedToInternet)))
        await #expect(throws: ReaderError.noNetwork) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func timeoutMaps() async {
        let p = ClaudeProvider(model: "m", apiKey: "k", transport: FakeTransport(failure: URLError(.timedOut)))
        await #expect(throws: ReaderError.timeout) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func requestShape() throws {
        let r = try ClaudeProvider.makeRequest(model: "claude-sonnet-5-5", apiKey: "k", request: sampleRequest)
        #expect(r.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(r.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(r.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try jsonBody(r)
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["stream"] as? Bool == true)
        #expect(body["system"] as? String == "sys")
        #expect((body["messages"] as? [[String: String]])?.first?["role"] == "user")
    }

    @Test func modelList() throws {
        #expect(ClaudeProvider.parseModelList(Data(try fixture("claude_models.json").utf8)) == ["claude-sonnet-5-5", "claude-haiku-5-5"])
    }
}

@Suite struct OpenAICompatibleTests {
    let base = URL(string: "http://localhost:1234/v1")!

    @Test func streamsTextFromFixture() async throws {
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: base, model: "qwen3-8b", transport: FakeTransport(body: try fixture("openai_stream.sse")))
        #expect(try await collect(p.stream(sampleRequest)) == "磷酸铁锂更便宜。")
    }

    @Test func serverNotRunning() async {
        let p = OpenAICompatibleProvider(kind: .ollama, baseURL: base, model: "m", transport: FakeTransport(failure: URLError(.cannotConnectToHost)))
        await #expect(throws: ReaderError.serverNotRunning(.ollama)) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func noModelLoaded() async throws {
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: base, model: "qwen3-8b", transport: FakeTransport(status: 404, body: try fixture("lmstudio_no_model.json")))
        await #expect(throws: ReaderError.modelNotLoaded("qwen3-8b", .lmStudio)) { _ = try await collect(p.stream(sampleRequest)) }
    }

    @Test func ollamaModelNotFound() {
        let body = "{\"error\":{\"message\":\"model \\\"x\\\" not found, try pulling it first\",\"type\":\"api_error\"}}"
        #expect(OpenAICompatibleProvider.mapHTTP(status: 404, body: body, model: "x", kind: .ollama) == .modelNotLoaded("x", .ollama))
    }

    @Test func contextTooLong() {
        #expect(OpenAICompatibleProvider.mapHTTP(status: 400, body: "{\"error\":\"Trying to keep the first 5000 tokens when context overflows. n_ctx: 4096\"}", model: "m", kind: .lmStudio) == .contextTooLong)
    }

    @Test func requestShapeAndModelList() throws {
        let r = try OpenAICompatibleProvider.makeRequest(baseURL: base, model: "m", request: sampleRequest)
        #expect(r.url?.absoluteString == "http://localhost:1234/v1/chat/completions")
        let body = try jsonBody(r)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.first?["role"] == "system")
        #expect(messages.count == 2)
        #expect(OpenAICompatibleProvider.parseModelList(Data(try fixture("openai_models.json").utf8)) == ["gemma-3-4b", "qwen3-8b"])
    }
}

@Suite struct DemoProviderTests {
    @Test func errCasesThrow() async {
        for (name, expected) in [("nokey", ReaderError.noAPIKey), ("badkey", .badAPIKey), ("rate", .rateLimited), ("busy", .overloaded),
                                 ("offline", .noNetwork), ("server", .serverNotRunning(.lmStudio)), ("long", .contextTooLong), ("timeout", .timeout)] {
            let req = ModelRequest(system: "", turns: [], kind: .ask, question: "/err \(name)", quote: nil)
            await #expect(throws: expected) { _ = try await collect(DemoProvider(chunkDelay: .milliseconds(1)).stream(req)) }
        }
    }

    @Test func translatesSampleParagraph() async throws {
        let req = ModelRequest(system: "", turns: [], kind: .translate, question: "", quote: "Most adults need about seven to nine hours of sleep each night.")
        let out = try await collect(DemoProvider(chunkDelay: .milliseconds(1)).stream(req))
        #expect(out.contains("睡眠"))
    }
}

@Suite struct ProviderConfigTests {
    @Test func validation() {
        #expect(throws: ReaderError.noAPIKey) { try ProviderConfig(kind: .claude, model: "m", baseURL: "", apiKey: nil).makeProvider(transport: FakeTransport()) }
        #expect(throws: ReaderError.noModelChosen) { try ProviderConfig(kind: .ollama, model: "", baseURL: "http://localhost:11434/v1").makeProvider(transport: FakeTransport()) }
    }

    @Test func inMemorySecretStore() throws {
        let s = InMemorySecretStore()
        try s.write("abc", account: "a")
        #expect(s.read(account: "a") == "abc")
        s.delete(account: "a")
        #expect(s.read(account: "a") == nil)
    }
}

@Suite struct ProviderCatalogTests {
    @Test func everyKindHasAPresetInPickerOrder() {
        #expect(ProviderCatalog.all.map(\.kind) == ProviderKind.allCases)
        for kind in ProviderKind.allCases { #expect(kind.preset.kind == kind) }
    }

    @Test func accountsAreUniqueAndClaudeKeepsStage1Account() {
        let accounts = ProviderCatalog.all.map(\.keychainAccount)
        #expect(Set(accounts).count == accounts.count)
        #expect(ProviderKind.claude.preset.keychainAccount == "anthropic-api-key")
        #expect(ProviderKind.deepSeek.preset.keychainAccount == "deepSeek-api-key")
    }

    @Test func onlinePresetsAreComplete() throws {
        for p in ProviderCatalog.all where p.group == .international || p.group == .chinese {
            let url = try #require(URL(string: p.defaultBaseURL), "\(p.kind)")
            #expect(url.scheme == "https", "\(p.kind)")
            #expect(p.needsAPIKey)
            #expect(p.keyPageURL?.scheme == "https", "\(p.kind)")
            #expect(!p.suggestedModels.isEmpty, "\(p.kind)")
            #expect(Set(p.suggestedModels).count == p.suggestedModels.count)
            #expect(!p.defaultBaseURL.hasSuffix("/"), "\(p.kind)")
        }
    }

    @Test func localAndCustomPresets() {
        for kind in [ProviderKind.lmStudio, .ollama] {
            let p = kind.preset
            #expect(p.group == .local && kind.isLocal && !p.needsAPIKey && p.keyPageURL == nil)
            #expect(p.defaultBaseURL.hasPrefix("http://localhost:"))
            #expect(ProviderCatalog.localAppBundleID(for: kind) != nil)
        }
        #expect(ProviderKind.lmStudio.defaultBaseURL == "http://localhost:1234/v1")
        #expect(ProviderKind.ollama.defaultBaseURL == "http://localhost:11434/v1")
        #expect(ProviderKind.custom.defaultBaseURL.isEmpty && ProviderKind.custom.preset.group == .custom)
        #expect(ProviderKind.claude.preset.api == .anthropic)
        #expect(ProviderKind.claude.preset.suggestedModels.first == ProviderKind.claudeDefaultModel)
    }

    @Test func groupsCoverEveryKindOnce() {
        let grouped = [ProviderGroup.international, .chinese, .local, .subscription, .custom].flatMap { group in ProviderCatalog.all.filter { $0.group == group }.map(\.kind) }
        #expect(Set(grouped) == Set(ProviderKind.allCases) && grouped.count == ProviderKind.allCases.count)
    }

    @Test func onlineProvidersNeedAKeyBeforeBuilding() {
        #expect(throws: ReaderError.noAPIKey) { try ProviderConfig(kind: .deepSeek, model: "m", baseURL: "https://x/v1").makeProvider(transport: FakeTransport()) }
        #expect((try? ProviderConfig(kind: .custom, model: "m", baseURL: "http://10.0.0.2:8000/v1").makeProvider(transport: FakeTransport())) != nil)
        #expect(throws: ReaderError.invalidServerAddress) { try ProviderConfig(kind: .custom, model: "m", baseURL: "nope").makeProvider(transport: FakeTransport()) }
    }
}

@Suite struct ThinkingTests {
    let base = URL(string: "http://localhost:1234/v1")!

    @Test func decodesReasoningContentAsThinking() throws {
        let line = "{\"choices\":[{\"delta\":{\"content\":\"\",\"reasoning_content\":\"hmm\"}}]}"
        #expect(try OpenAICompatibleProvider.decode(data: line, model: "m", kind: .lmStudio) == .thinking("hmm"))
        let openRouter = "{\"choices\":[{\"delta\":{\"reasoning\":\"hmm\"}}]}"
        #expect(try OpenAICompatibleProvider.decode(data: openRouter, model: "m", kind: .openRouter) == .thinking("hmm"))
    }

    @Test func reasoningContentStreamsAsThinkingThenText() async throws {
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: base, model: "m", transport: FakeTransport(body: try fixture("openai_reasoning_stream.sse")))
        let events = try await collectEvents(p.stream(sampleRequest))
        #expect(events == [.thinking("The user asks"), .thinking(" which is cheaper."), .text("LFP is "), .text("cheaper.")])
    }

    @Test func inlineThinkTagsSplitAcrossChunks() async throws {
        let p = OpenAICompatibleProvider(kind: .lmStudio, baseURL: base, model: "m", transport: FakeTransport(body: try fixture("openai_think_tags_stream.sse")))
        let events = try await collectEvents(p.stream(sampleRequest))
        let thinking = events.compactMap { if case .thinking(let t) = $0 { t } else { nil } }.joined()
        let text = events.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        #expect(thinking == "Compare cost per kWh.")
        #expect(text == "LFP is cheaper.")
    }

    @Test func splitterPassesPlainTextAndHoldsBackOnlyPossibleTags() {
        var s = ThinkTagSplitter()
        #expect(s.feed("a ") == [.text("a ")])
        var plain = ThinkTagSplitter()
        var out = plain.feed("x <") + plain.feed("b> y") + plain.flush()
        let joined = out.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        #expect(joined == "x <b> y")
        out = []
        var dangling = ThinkTagSplitter()
        out += dangling.feed("done <thi")
        out += dangling.flush()
        #expect(out.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() == "done <thi")
    }

    @Test func claudeThinkingDelta() throws {
        let event = SSEEvent(name: nil, data: "{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hmm\"}}")
        #expect(try ClaudeProvider.decode(event: event) == .thinking("hmm"))
    }
}

@Suite struct ModelDiscoveryTests {
    @Test func lmStudioV0KeepsChatModelsAndFindsLoaded() throws {
        let listing = ModelDiscovery.parseLMStudioV0(Data(try fixture("lmstudio_v0_models.json").utf8))
        #expect(listing.models == ["gemma-4-12b", "qwen3.8-27b-mlx"])
        #expect(listing.loaded == ["qwen3.8-27b-mlx"])
    }

    @Test func ollamaTagsAndPs() throws {
        #expect(ModelDiscovery.parseOllamaTags(Data(try fixture("ollama_tags.json").utf8)).models == ["llama3.2:3b", "qwen3:8b"])
        #expect(ModelDiscovery.parseOllamaTags(Data(try fixture("ollama_ps.json").utf8)).models == ["qwen3:8b"])
        #expect(ModelDiscovery.parseOllamaTags(Data("garbage".utf8)).models.isEmpty)
    }

    @Test func rootStripsV1() {
        #expect(ModelDiscovery.root(of: URL(string: "http://localhost:1234/v1")!).absoluteString == "http://localhost:1234")
        #expect(ModelDiscovery.root(of: URL(string: "http://localhost:1234/v1/")!).absoluteString == "http://localhost:1234")
        #expect(ModelDiscovery.root(of: URL(string: "http://localhost:11434")!).absoluteString == "http://localhost:11434")
    }

    @Test func lmStudioUsesV0() async throws {
        let t = RoutedTransport(["/api/v0/models": (200, try fixture("lmstudio_v0_models.json"))])
        let listing = try await ModelDiscovery.discover(ProviderConfig(kind: .lmStudio, model: "", baseURL: "http://localhost:1234/v1"), transport: t)
        #expect(listing.loaded == ["qwen3.8-27b-mlx"])
        #expect(t.requests.map { $0.url?.path } == ["/api/v0/models"])
    }

    @Test func lmStudioFallsBackToV1Models() async throws {
        let t = RoutedTransport(["/v1/models": (200, try fixture("openai_models.json"))])
        let listing = try await ModelDiscovery.discover(ProviderConfig(kind: .lmStudio, model: "", baseURL: "http://localhost:1234/v1"), transport: t)
        #expect(listing.models == ["gemma-3-4b", "qwen3-8b"] && listing.loaded.isEmpty)
    }

    @Test func ollamaCombinesTagsAndPs() async throws {
        let t = RoutedTransport(["/api/tags": (200, try fixture("ollama_tags.json")), "/api/ps": (200, try fixture("ollama_ps.json"))])
        let listing = try await ModelDiscovery.discover(ProviderConfig(kind: .ollama, model: "", baseURL: "http://localhost:11434/v1"), transport: t)
        #expect(listing == ModelListing(models: ["llama3.2:3b", "qwen3:8b"], loaded: ["qwen3:8b"]))
    }

    @Test func connectionRefusedOnLocalMapsToServerNotRunning() async {
        let t = RoutedTransport([:], failure: URLError(.cannotConnectToHost))
        await #expect(throws: ReaderError.serverNotRunning(.lmStudio)) {
            _ = try await ModelDiscovery.discover(ProviderConfig(kind: .lmStudio, model: "", baseURL: "http://localhost:1234/v1"), transport: t)
        }
    }

    @Test func onlineListSendsBearerKeyAndCleansIds() async throws {
        let body = "{\"data\":[{\"id\":\"models/gemini-2.5-flash\"},{\"id\":\"models/gemini-2.5-pro\"}]}"
        let t = RoutedTransport(["/v1beta/openai/models": (200, body)])
        let listing = try await ModelDiscovery.discover(ProviderConfig(kind: .gemini, model: "", baseURL: ProviderKind.gemini.defaultBaseURL, apiKey: "K"), transport: t)
        #expect(listing.models == ["gemini-2.5-flash", "gemini-2.5-pro"])
        #expect(t.requests.first?.value(forHTTPHeaderField: "authorization") == "Bearer K")
    }

    @Test func rejectedKeyMapsToBadAPIKey() async {
        let t = RoutedTransport(["/v1/models": (401, "{\"error\":{\"message\":\"Incorrect API key\"}}")])
        await #expect(throws: ReaderError.badAPIKey) {
            _ = try await ModelDiscovery.discover(ProviderConfig(kind: .openAI, model: "", baseURL: "https://api.openai.com/v1", apiKey: "bad"), transport: t)
        }
    }

    @Test func openAIListDropsNonChatModels() {
        let body = "{\"data\":[{\"id\":\"gpt-5\"},{\"id\":\"text-embedding-3-small\"},{\"id\":\"whisper-1\"},{\"id\":\"dall-e-3\"}]}"
        #expect(OpenAICompatibleProvider.parseModelList(Data(body.utf8), kind: .openAI) == ["gpt-5"])
    }

    @Test func chatRequestCarriesBearerKey() throws {
        let r = try OpenAICompatibleProvider.makeRequest(baseURL: URL(string: "https://api.deepseek.com/v1")!, model: "deepseek-chat", request: sampleRequest, apiKey: "K")
        #expect(r.value(forHTTPHeaderField: "authorization") == "Bearer K")
        let local = try OpenAICompatibleProvider.makeRequest(baseURL: URL(string: "http://localhost:1234/v1")!, model: "m", request: sampleRequest)
        #expect(local.value(forHTTPHeaderField: "authorization") == nil)
    }
}

@Suite struct KeychainNamingTests {
    // Only builds query dictionaries: no Keychain calls.
    @Test func serviceNameIsTheAppsOwn() {
        #expect(KeychainStore.defaultService == "local.hutototo.AIReader")
        #expect(KeychainStore().service == KeychainStore.defaultService)
    }

    @Test func dataProtectionQueryAvoidsPrompts() {
        let store = KeychainStore(service: "test.service")
        let q = store.query("deepSeek-api-key", dataProtection: true)
        #expect(q[kSecAttrService as String] as? String == "test.service")
        #expect(q[kSecAttrAccount as String] as? String == "deepSeek-api-key")
        #expect(q[kSecUseDataProtectionKeychain as String] as? Bool == true)
        let add = store.addAttributes("a", data: Data("v".utf8), dataProtection: true)
        #expect(add[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String)
        #expect(store.query("a", dataProtection: false)[kSecUseDataProtectionKeychain as String] == nil)
    }
}
