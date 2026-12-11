import Foundation

// OWNER: Worker A. Signatures `ProviderCatalog.all` / `preset(for:)` are frozen.
// Base URLs, key pages and model ids come from memory of each vendor's docs (no network calls were made).
// Entries marked UNSURE should be re-checked against the vendor's docs. The live model list (fetched once
// a key works) replaces `suggestedModels`, so a stale suggestion is a minor problem.

public enum ProviderCatalog {
    /// In picker order.
    public static let all: [ProviderPreset] = ProviderKind.allCases.map(preset(for:))

    /// Presets grouped for the Settings picker, in display order.
    public static func presets(in group: ProviderGroup) -> [ProviderPreset] {
        all.filter { $0.group == group }
    }

    public static func preset(for kind: ProviderKind) -> ProviderPreset {
        func p(_ name: String, _ group: ProviderGroup, _ api: ProviderAPI = .openAICompatible, url: String,
               keys: String?, models: [String] = [], needsKey: Bool = true) -> ProviderPreset {
            ProviderPreset(kind: kind, displayName: name, group: group, api: api, defaultBaseURL: url,
                           keyPageURL: keys.flatMap(URL.init(string:)), suggestedModels: models,
                           needsAPIKey: needsKey, keychainAccount: keychainAccount(for: kind))
        }
        switch kind {
        case .claude:
            // UNSURE: Anthropic moved the console to platform.claude.com; console.anthropic.com redirects there.
            return p("Claude", .international, .anthropic, url: "https://api.anthropic.com",
                     keys: "https://console.anthropic.com/settings/keys",
                     models: [ProviderKind.claudeDefaultModel, "claude-opus-5-5", "claude-haiku-5-5"])
        case .openAI:
            // UNSURE: model ids follow the pricing table in ~/.agents/skills/commander (checked 2026-12-07).
            return p("OpenAI", .international, url: "https://api.openai.com/v1",
                     keys: "https://platform.openai.com/api-keys",
                     models: ["gpt-6.1-sol", "gpt-6-luna", "gpt-5.6-terra"])
        case .gemini:
            // OpenAI-compatible endpoint (documented by Google). UNSURE: newest Gemini ids.
            return p("Google Gemini", .international, url: "https://generativelanguage.googleapis.com/v1beta/openai",
                     keys: "https://aistudio.google.com/apikey",
                     models: ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.5-flash-lite"])
        case .openRouter:
            // UNSURE: slugs change often; the live list is authoritative.
            return p("OpenRouter", .international, url: "https://openrouter.ai/api/v1",
                     keys: "https://openrouter.ai/settings/keys",
                     models: ["anthropic/claude-sonnet-4.5", "openai/gpt-5", "google/gemini-2.5-flash", "deepseek/deepseek-chat"])
        case .deepSeek:
            return p("DeepSeek", .chinese, url: "https://api.deepseek.com/v1",
                     keys: "https://platform.deepseek.com/api_keys",
                     models: ["deepseek-chat", "deepseek-reasoner"])
        case .qwen:
            // International accounts use dashscope-intl.aliyuncs.com instead (editable in Settings).
            // UNSURE: console deep link.
            return p("Qwen (Bailian)", .chinese, url: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                     keys: "https://bailian.console.aliyun.com/?tab=model#/api-key",
                     models: ["qwen-plus", "qwen-max", "qwen-turbo"])
        case .kimi:
            // api.moonshot.cn is the mainland endpoint; api.moonshot.ai is the international one.
            // UNSURE: K2 model ids.
            return p("Kimi (Moonshot)", .chinese, url: "https://api.moonshot.cn/v1",
                     keys: "https://platform.moonshot.cn/console/api-keys",
                     models: ["kimi-k2-0905-preview", "kimi-k2-turbo-preview", "moonshot-v1-32k"])
        case .glm:
            return p("GLM (Zhipu)", .chinese, url: "https://open.bigmodel.cn/api/paas/v4",
                     keys: "https://open.bigmodel.cn/usercenter/proj-mgmt/apikeys",
                     models: ["glm-4.6", "glm-4.5-air", "glm-4-plus"])
        case .doubao:
            // UNSURE: Ark often wants an endpoint id ("ep-…") created in the console instead of a model name,
            // and model ids carry a date suffix. The custom text entry in Settings covers that.
            return p("Doubao (Volcengine)", .chinese, url: "https://ark.cn-beijing.volces.com/api/v3",
                     keys: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey",
                     models: ["doubao-seed-1-6-250615", "doubao-1-5-pro-32k-250115"])
        case .custom:
            // The key is optional: many self-hosted gateways have none.
            return p("Custom (OpenAI-compatible)", .custom, url: "", keys: nil, needsKey: false)
        case .lmStudio:
            return p("LM Studio", .local, url: "http://localhost:1234/v1", keys: nil, needsKey: false)
        case .ollama:
            return p("Ollama", .local, url: "http://localhost:11434/v1", keys: nil, needsKey: false)
        case .customTool:
            return p("Custom tool", .subscription, .subprocess, url: "", keys: nil, needsKey: false)
        case .claudeCode:
            return p("Claude Code", .subscription, .subprocess, url: "", keys: nil,
                     models: SubscriptionTool.claudeCode.suggestedModels, needsKey: false)
        case .codexCLI:
            return p("Codex", .subscription, .subprocess, url: "", keys: nil,
                     models: SubscriptionTool.codex.suggestedModels, needsKey: false)
        case .geminiAgy:
            return p("Gemini (Antigravity)", .subscription, .subprocess, url: "", keys: nil,
                     models: SubscriptionTool.gemini.suggestedModels, needsKey: false)
        }
    }

    /// Stage 1 stored the Claude key under "anthropic-api-key"; keep it so the old key survives.
    public static func keychainAccount(for kind: ProviderKind) -> String {
        kind == .claude ? "anthropic-api-key" : "\(kind.rawValue)-api-key"
    }

    /// Bundle ids of the local-server apps, used to tell "app open, server off" from "app not running".
    /// UNSURE: Ollama's bundle id (the Electron-based mac app).
    public static func localAppBundleID(for kind: ProviderKind) -> String? {
        switch kind {
        case .lmStudio: "ai.elementlabs.lmstudio"
        case .ollama: "com.electron.ollama"
        default: nil
        }
    }
}
