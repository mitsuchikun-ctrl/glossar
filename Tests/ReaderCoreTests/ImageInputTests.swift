import Foundation
import Testing
@testable import ReaderCore

private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
private let picture = ImageAttachment(png: pngBytes, description: "Page 4 of the document. The box is a red rectangle.",
                                      pixelWidth: 10, pixelHeight: 10)

private func imageRequest(images: [ImageAttachment] = [picture]) -> ModelRequest {
    ModelRequest(system: "RULES",
                 turns: [ChatTurn(role: .user, text: "Earlier question"), ChatTurn(role: .assistant, text: "Earlier answer"),
                         ChatTurn(role: .user, text: "What is in the box?")],
                 kind: .ask, question: "What is in the box?", quote: "Cells cost 20% less.", images: images)
}

private func json(_ request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite struct ImageCapabilityTests {
    @Test func hostedFamilies() {
        #expect(ImageCapability.supportsImages(kind: .claude, model: "claude-opus-5-5"))
        #expect(ImageCapability.supportsImages(kind: .claude, model: "claude-haiku-4-5"))
        #expect(ImageCapability.supportsImages(kind: .openAI, model: "gpt-4o-mini"))
        #expect(ImageCapability.supportsImages(kind: .openAI, model: "gpt-5.6-terra"))
        #expect(ImageCapability.supportsImages(kind: .openAI, model: "o3"))
        #expect(!ImageCapability.supportsImages(kind: .openAI, model: "o1-mini"))
        #expect(!ImageCapability.supportsImages(kind: .openAI, model: "gpt-3.5-turbo"))
        #expect(ImageCapability.supportsImages(kind: .gemini, model: "gemini-4-hydrogen-high"))
        #expect(ImageCapability.supportsImages(kind: .openRouter, model: "anthropic/claude-sonnet-5-5"))
        #expect(ImageCapability.supportsImages(kind: .openRouter, model: "openai/gpt-4o"))
    }

    @Test func chineseAndOpenVisionVariants() {
        #expect(ImageCapability.supportsImages(kind: .qwen, model: "qwen3-vl-plus"))
        #expect(!ImageCapability.supportsImages(kind: .qwen, model: "qwen-plus"))
        #expect(ImageCapability.supportsImages(kind: .glm, model: "glm-4.5v"))
        #expect(!ImageCapability.supportsImages(kind: .glm, model: "glm-4.5"))
        #expect(ImageCapability.supportsImages(kind: .doubao, model: "doubao-1-5-vision-pro"))
        #expect(!ImageCapability.supportsImages(kind: .deepSeek, model: "deepseek-chat"))
        #expect(ImageCapability.supportsImages(kind: .ollama, model: "llama3.2-vision:11b"))
        #expect(!ImageCapability.supportsImages(kind: .ollama, model: "qwen3:8b"))
    }

    @Test func subscriptionTools() {
        #expect(ImageCapability.supportsImages(kind: .claudeCode, model: "claude-sonnet-5-5"))
        #expect(ImageCapability.supportsImages(kind: .codexCLI, model: "gpt-5.6-terra"))
        #expect(!ImageCapability.supportsImages(kind: .geminiAgy, model: "gemini-4-hydrogen-high"))
    }

    @Test func lmStudioVisionListFromFixture() throws {
        let vision = ImageCapability.parseLMStudioVisionModels(Data(try fixture("lmstudio_v0_models.json").utf8))
        #expect(vision == ["gemma-4-12b"])
        #expect(ImageCapability.parseLMStudioVisionModels(Data("nope".utf8)).isEmpty)
        #expect(ImageCapability.supportsImages(kind: .lmStudio, model: "my-custom-vlm", lmStudioVisionModels: ["my-custom-vlm"]))
        #expect(!ImageCapability.supportsImages(kind: .lmStudio, model: "qwen3.8-27b-mlx", lmStudioVisionModels: vision))
        // The discovery listing carries the same set.
        let listing = ModelDiscovery.parseLMStudioV0(Data(try fixture("lmstudio_v0_models.json").utf8))
        #expect(listing.vision == ["gemma-4-12b"])
    }
}

@Suite struct ImageRequestBodyTests {
    @Test func claudeSendsImageBlockOnLastTurnOnly() throws {
        let body = try json(ClaudeProvider.makeRequest(model: "claude-sonnet-5-5", apiKey: "k", request: imageRequest()))
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 3)
        #expect(messages[0]["content"] as? String == "Earlier question")
        #expect(messages[1]["content"] as? String == "Earlier answer")
        let blocks = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(blocks.map { $0["type"] as? String } == ["text", "image", "text"])
        #expect(blocks[0]["text"] as? String == picture.description)
        let source = try #require(blocks[1]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == pngBytes.base64EncodedString())
        #expect(blocks[2]["text"] as? String == "What is in the box?")
    }

    @Test func claudeWithoutImagesIsUnchanged() throws {
        let body = try json(ClaudeProvider.makeRequest(model: "m", apiKey: "k", request: imageRequest(images: [])))
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages[2]["content"] as? String == "What is in the box?")
    }

    @Test func openAISendsDataURLParts() throws {
        let url = URL(string: "http://localhost:1234/v1")!
        let body = try json(OpenAICompatibleProvider.makeRequest(baseURL: url, model: "gemma-4-12b", request: imageRequest()))
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 4)   // system + 3 turns
        #expect(messages[1]["content"] as? String == "Earlier question")
        let parts = try #require(messages[3]["content"] as? [[String: Any]])
        #expect(parts.map { $0["type"] as? String } == ["text", "image_url", "text"])
        let image = try #require(parts[1]["image_url"] as? [String: Any])
        #expect(image["url"] as? String == "data:image/png;base64," + pngBytes.base64EncodedString())
    }

    @Test func openAIWithoutImagesKeepsPlainStrings() throws {
        let url = URL(string: "http://localhost:1234/v1")!
        let body = try json(OpenAICompatibleProvider.makeRequest(baseURL: url, model: "m", request: imageRequest(images: [])))
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages[3]["content"] as? String == "What is in the box?")
    }
}

@Suite struct ImageCLITests {
    private let exe = URL(fileURLWithPath: "/bin/echo")

    private func freshDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ImageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func claudeCodeUsesStreamJsonInput() throws {
        let dir = try freshDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spec = try SubscriptionTool.claudeCode.makeSpec(executable: exe, model: "claude-sonnet-5-5", request: imageRequest(), workDirectory: dir)
        let i = try #require(spec.arguments.firstIndex(of: "--input-format"))
        #expect(spec.arguments[i + 1] == "stream-json")
        let line = try #require(spec.stdin)
        #expect(line.hasSuffix("\n") && line.filter { $0 == "\n" }.count == 1)
        let message = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(message["type"] as? String == "user")
        let content = try #require((message["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image", "text"])
        #expect((content[1]["source"] as? [String: Any])?["data"] as? String == pngBytes.base64EncodedString())
    }

    @Test func claudeCodeWithoutImagesStaysText() throws {
        let dir = try freshDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spec = try SubscriptionTool.claudeCode.makeSpec(executable: exe, model: "m", request: imageRequest(images: []), workDirectory: dir)
        #expect(!spec.arguments.contains("--input-format"))
        #expect(spec.stdin?.contains("What is in the box?") == true)
    }

    @Test func codexAttachesTempFilesInWorkDirectory() throws {
        let dir = try freshDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let spec = try SubscriptionTool.codex.makeSpec(executable: exe, model: "gpt-5.6-terra", request: imageRequest(), workDirectory: dir)
        let i = try #require(spec.arguments.firstIndex(of: "-i"))
        let path = spec.arguments[i + 1]
        #expect(path.hasPrefix(dir.path) && path.hasSuffix(".png"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == pngBytes)
        #expect(spec.arguments.last == "-")
        #expect(spec.stdin?.contains(picture.description) == true)
    }

    @Test func agyDropsImagesSilently() throws {
        let dir = try freshDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let with = try SubscriptionTool.gemini.makeSpec(executable: exe, model: "m", request: imageRequest(), workDirectory: dir)
        let without = try SubscriptionTool.gemini.makeSpec(executable: exe, model: "m", request: imageRequest(images: []), workDirectory: dir)
        #expect(with.arguments == without.arguments)
        #expect(!with.arguments.joined().contains(pngBytes.base64EncodedString()))
    }
}

@Suite struct ImageFallbackAndDemoTests {
    @Test func providersWithoutVisionTellTheAppSo() {
        // The app asks before sending: unsupported models get the text-only path (no images in the request).
        #expect(!ImageCapability.supportsImages(kind: .deepSeek, model: "deepseek-reasoner"))
        #expect(!ImageCapability.supportsImages(kind: .custom, model: ""))
    }

    @Test func demoDescribesTheBox() async throws {
        var request = imageRequest()
        request.system = "Answer in English."
        request.quote = "Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs. More text."
        let text = try await collect(DemoProvider(chunkDelay: .zero, askWait: .zero).stream(request))
        #expect(text.contains("page 4"))
        #expect(text.contains("[[p.4: Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs.]]"))
    }

    @Test func demoAnswersChineseWhenAskedInChinese() async throws {
        var request = imageRequest()
        request.system = "Reply in Simplified Chinese."
        request.quote = "磷酸铁锂电池占装车量的 81%。"
        let text = try await collect(DemoProvider(chunkDelay: .zero, askWait: .zero).stream(request))
        #expect(text.contains("你框选的区域在第 4 页"))
        #expect(text.contains("[[第4页：磷酸铁锂电池占装车量的 81%。]]"))
    }
}
