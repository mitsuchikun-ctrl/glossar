import Foundation
import Testing
@testable import ReaderCore

// Stage 4, Worker 1: "Connect a model". Keys below are made-up shapes, not real keys.

@Suite struct KeyServiceGuessTests {
    @Test func knownPrefixes() {
        #expect(KeyServiceGuess.guess(apiKey: "sk-ant-api03-abcdefghijklmnopqrstuvwxyz") == .known(.claude))
        #expect(KeyServiceGuess.guess(apiKey: "sk-or-v1-0123456789abcdef0123456789abcdef") == .known(.openRouter))
        #expect(KeyServiceGuess.guess(apiKey: "AIzaSyA-abcdefghijklmnopqrstuvwxyz12345") == .known(.gemini))
        #expect(KeyServiceGuess.guess(apiKey: "sk-proj-abcdefghijklmnopqrstuvwxyz0123") == .known(.openAI))
        #expect(KeyServiceGuess.guess(apiKey: "sk-svcacct-abcdefghijklmnopqrstuvwxyz") == .known(.openAI))
    }

    @Test func doubaoUUIDAndGLMIdSecret() {
        #expect(KeyServiceGuess.guess(apiKey: "3f2b8c1e-9a4d-4e7b-8c2f-1a2b3c4d5e6f") == .known(.doubao))
        #expect(KeyServiceGuess.guess(apiKey: "0123456789abcdef0123456789abcdef.AbCdEfGh12345678") == .known(.glm))
        // Wrong id length: not GLM.
        #expect(KeyServiceGuess.guess(apiKey: "0123456789abcdef.AbCdEfGh12345678") == .unknown)
    }

    @Test func plainSkIsAmbiguous() {
        let g = KeyServiceGuess.guess(apiKey: "sk-0123456789abcdef0123456789abcdef")
        #expect(g == .ambiguous(KeyServiceGuess.lookAlikeServices))
        if case .ambiguous(let list) = g {
            #expect(list.contains(.openAI) && list.contains(.deepSeek) && list.contains(.qwen) && list.contains(.kimi))
            #expect(!list.contains(.claude))
        }
    }

    @Test func unknownAndTrimming() {
        #expect(KeyServiceGuess.guess(apiKey: "") == .unknown)
        #expect(KeyServiceGuess.guess(apiKey: "sk-ant-") == .unknown) // too short to judge
        #expect(KeyServiceGuess.guess(apiKey: "hello world this is not a key") == .unknown)
        #expect(KeyServiceGuess.guess(apiKey: "xyz_0123456789abcdefghij") == .unknown)
        #expect(KeyServiceGuess.guess(apiKey: "  sk-ant-api03-abcdefghijklmnop\n") == .known(.claude))
    }

    @Test func menuServicesAreAPIOnly() {
        for kind in KeyServiceGuess.apiServices + KeyServiceGuess.lookAlikeServices {
            #expect(kind.connectionType == .api)
            #expect(kind.preset.needsAPIKey)
        }
    }
}

@Suite struct ConnectionTypeTests {
    @Test func mapping() {
        for kind in [ProviderKind.claude, .openAI, .gemini, .openRouter, .deepSeek, .qwen, .kimi, .glm, .doubao, .custom] {
            #expect(kind.connectionType == .api)
        }
        for kind in [ProviderKind.claudeCode, .codexCLI, .geminiAgy, .customTool] {
            #expect(kind.connectionType == .aiBot)
        }
        #expect(ProviderKind.lmStudio.connectionType == .local)
        #expect(ProviderKind.ollama.connectionType == .local)
    }

    @Test func rawValuesNeverRenamed() {
        // Saved settings use these; renaming one would lose the user's choice.
        #expect(ProviderKind.claude.rawValue == "claude")
        #expect(ProviderKind.lmStudio.rawValue == "lmStudio")
        #expect(ProviderKind.claudeCode.rawValue == "claudeCode")
        #expect(ProviderKind.custom.rawValue == "custom")
        #expect(ProviderCatalog.keychainAccount(for: .claude) == "anthropic-api-key")
    }
}

@Suite struct LocalDetectionTests {
    @Test func preferredModelPrefersLoaded() {
        let listing = ModelListing(models: ["a", "b", "c"], loaded: ["b"])
        #expect(ModelDiscovery.preferredModel(in: listing, current: nil) == "b")
        #expect(ModelDiscovery.preferredModel(in: listing, current: "a") == "b")
        #expect(ModelDiscovery.preferredModel(in: listing, current: "b") == "b")
        let none = ModelListing(models: ["a", "c"])
        #expect(ModelDiscovery.preferredModel(in: none, current: "c") == "c")
        #expect(ModelDiscovery.preferredModel(in: none, current: nil) == "a")
        #expect(ModelDiscovery.preferredModel(in: ModelListing(models: []), current: nil) == nil)
    }

    @Test func lmStudioRunningReportsLoadedModel() async {
        let body = #"{"data":[{"id":"qwen3.8-27b","type":"llm","state":"loaded"},{"id":"other","type":"llm","state":"not-loaded"}]}"#
        let transport = RoutedTransport(["/api/v0/models": (200, body)])
        let state = await ModelDiscovery.detectLocal(.lmStudio, baseURL: "http://localhost:1234/v1", appRunning: true, transport: transport)
        guard case .running(let model, _) = state else { Issue.record("expected running"); return }
        #expect(model == "qwen3.8-27b")
        #expect(transport.requests.allSatisfy { $0.url?.host == "localhost" })
    }

    @Test func serverOffVersusNotRunning() async {
        let refused = RoutedTransport([:], failure: URLError(.cannotConnectToHost))
        #expect(await ModelDiscovery.detectLocal(.lmStudio, baseURL: "", appRunning: true, transport: refused) == .serverOff)
        #expect(await ModelDiscovery.detectLocal(.ollama, baseURL: "", appRunning: false, transport: refused) == .notRunning)
    }

    @Test func nonLocalKindsAreNeverContacted() async {
        let transport = RoutedTransport([:])
        #expect(await ModelDiscovery.detectLocal(.claude, baseURL: "https://api.anthropic.com", appRunning: true, transport: transport) == .notRunning)
        #expect(transport.requests.isEmpty)
    }
}
