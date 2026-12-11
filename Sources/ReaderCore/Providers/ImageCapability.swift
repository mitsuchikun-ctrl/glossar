import Foundation

// OWNER: Worker I. Signatures frozen (specs/stage3-interfaces.md §1).

/// Which models can see images (Box and ask). Pure data; no network here (discovery fetches, this parses).
public enum ImageCapability {
    /// Whether `model` on `kind` accepts image input. `lmStudioVisionModels`: ids LM Studio's `/api/v0/models`
    /// reports with `type: "vlm"` (nil = not checked yet; then only the known-vision name lists decide).
    /// Subscription tools: true only if the tool's CLI can take an image (Claude Code stream-json, Codex `-i`).
    public static func supportsImages(kind: ProviderKind, model: String, lmStudioVisionModels: Set<String>? = nil) -> Bool {
        switch kind {
        case .claudeCode, .codexCLI: return true
        case .geminiAgy: return false   // `agy --help` has no image option
        case .claude: return isClaudeVision(model.isEmpty ? ProviderKind.claudeDefaultModel : model.lowercased())
        case .gemini: return !model.lowercased().contains("embed") && !model.isEmpty
        case .lmStudio:
            if let set = lmStudioVisionModels, set.contains(model) { return true }
            return nameSaysVision(model.lowercased())
        default:
            return nameSaysVision(model.lowercased())
        }
    }

    /// Ids with `type: "vlm"` in an LM Studio `/api/v0/models` body. Malformed body → empty.
    public static func parseLMStudioVisionModels(_ body: Data) -> Set<String> {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return [] }
        return Set(data.compactMap { item in
            (item["type"] as? String) == "vlm" ? item["id"] as? String : nil
        })
    }

    // MARK: Name lists

    /// Claude 3 and later all read images; Claude 2 and Instant do not.
    static func isClaudeVision(_ id: String) -> Bool {
        if id.contains("claude-2") || id.contains("instant") { return false }
        return ["claude", "opus", "sonnet", "haiku", "fable", "mythos"].contains(where: id.contains)
    }

    /// Model ids that say "I take pictures": hosted families (also as OpenRouter ids like `openai/gpt-4o`) and
    /// vision variants of open / Chinese models.
    static func nameSaysVision(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        if ["embed", "whisper", "tts", "rerank", "gpt-oss", "gpt-3"].contains(where: id.contains) { return false }
        if isClaudeVision(id) && id.contains("claude") { return true }
        if id.contains("gemini") { return true }
        if ["gpt-4o", "gpt-4.1", "gpt-4.5", "gpt-4-turbo", "gpt-4-vision", "gpt-5", "gpt-6", "chatgpt-4o"].contains(where: id.contains) { return true }
        // OpenAI o-series reasoning models (o1-mini and o1-preview are text-only).
        if id.range(of: #"(^|[/:])o[134](-|$)"#, options: .regularExpression) != nil {
            return id.range(of: #"o1-(mini|preview)"#, options: .regularExpression) == nil
        }
        let marks = ["vision", "-vl", "vl-", "vl_", "qwen2.5vl", "qwen3vl", "qwen2vl", "qvq", "-omni", "llava", "pixtral", "minicpm-v",
                     "gemma-3", "gemma3", "llama3.2-vision", "llama-3.2-vision", "llama-4", "internvl", "molmo", "kimi-latest"]
        if marks.contains(where: id.contains) { return true }
        // GLM vision variants: glm-4v, glm-4.5v, glm-4.6v, glm-5v.
        if id.range(of: #"glm-\d(\.\d)?v"#, options: .regularExpression) != nil { return true }
        return false
    }
}
