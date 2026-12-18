import Foundation

// What Glossar knows about mainstream AI apps (IDEAS.md v0.4, "Glossar knows the
// mainstream AI apps"). Researched on the official sites 2026-12-12; re-check before
// every release. Names appear only as results of what the user typed (U25): this list is never shown as a menu.

/// How Glossar can use an AI app.
public enum AIAppKind: String, Sendable, Codable, Hashable {
    /// Has an official command-line version that answers one-off questions: Set Up connects it.
    case cli
    /// Works only with an API key (OpenAI-compatible): Glossar sends the user to API settings, address filled in.
    case apiOnly
    /// A chat app with no way for another app to ask it: Glossar uses `leadsTo` (the same company's CLI or API).
    case chatApp
    /// Runs on this Mac (Local model path).
    case local
}

public struct AIAppEntry: Sendable, Hashable, Identifiable {
    public let id: String
    /// Shown in the guide and the Add AI Bot window ("Install Doubao CLI's command-line version" etc.).
    public let displayName: String
    public let kind: AIAppKind
    /// What people type, any language. Matched after `AIAppCatalog.key(_:)` normalisation.
    public let names: [String]
    /// CLI: the program's file name, e.g. "doubao".
    public let binary: String?
    /// CLI: arguments for one question; "{prompt}" is replaced, "{model}" too when a model is set.
    public let oneShotArguments: [String]
    /// CLI: the official install / getting-started page ([Open official guide]).
    public let installPage: URL?
    /// CLI: how to sign in, in plain steps for Glossar (it runs these for the user, never asks them to type).
    public let signIn: AISignIn
    /// API: server address (OpenAI-compatible base URL) filled in for the user.
    public let apiBaseURL: URL?
    /// Chat apps: the entry id to use instead (e.g. 豆包 app → doubao-cli).
    public let leadsTo: String?

    public init(id: String, displayName: String, kind: AIAppKind, names: [String], binary: String? = nil,
                oneShotArguments: [String] = [], installPage: URL? = nil, signIn: AISignIn = .none,
                apiBaseURL: URL? = nil, leadsTo: String? = nil) {
        self.id = id; self.displayName = displayName; self.kind = kind; self.names = names; self.binary = binary
        self.oneShotArguments = oneShotArguments; self.installPage = installPage; self.signIn = signIn
        self.apiBaseURL = apiBaseURL; self.leadsTo = leadsTo
    }
}

/// How a CLI app signs in. Glossar starts it; the user only finishes it in the browser or with their phone.
public enum AISignIn: Sendable, Hashable {
    case none
    /// Runs `binary` with these arguments; it opens a browser page.
    case browser(arguments: [String])
    /// Runs `binary` with these arguments; it shows a QR code to scan with the vendor's phone app.
    case qrCode(arguments: [String])
    /// The vendor's own sign-in page (no login command known).
    case page(URL)
}

public enum AIAppCatalog {
    /// Lower-cased, letters and digits only (Chinese characters kept): "Claude Code" → "claudecode", "豆包" → "豆包".
    public static func key(_ typed: String) -> String {
        String(typed.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// The entry for what the user typed, following `leadsTo` for chat apps (one hop). nil = unknown name.
    public static func match(_ typed: String) -> AIAppEntry? {
        let k = key(typed)
        guard !k.isEmpty, let hit = all.first(where: { $0.names.contains { key($0) == k } }) else { return nil }
        if hit.kind == .chatApp, let next = hit.leadsTo, let target = entry(id: next) { return target }
        return hit
    }

    public static func entry(id: String) -> AIAppEntry? { all.first { $0.id == id } }

    private static func u(_ s: String) -> URL? { URL(string: s) }

    /// The list. Order matters only for duplicate names (first wins).
    public static let all: [AIAppEntry] = [
        // CLI apps (connect directly)
        AIAppEntry(id: "claude-code", displayName: "Claude Code", kind: .cli,
                   names: ["Claude Code", "Claude", "Anthropic", "克劳德"], binary: "claude",
                   oneShotArguments: ["-p", "{prompt}"], installPage: u("https://code.claude.com/docs/en/setup"),
                   signIn: .browser(arguments: ["auth", "login"])),
        AIAppEntry(id: "codex", displayName: "Codex", kind: .cli,
                   names: ["Codex", "ChatGPT", "GPT", "OpenAI"], binary: "codex",
                   oneShotArguments: ["exec", "{prompt}"], installPage: u("https://learn.chatgpt.com/docs/codex/cli"),
                   signIn: .browser(arguments: ["login"])),
        AIAppEntry(id: "antigravity", displayName: "Gemini (Antigravity)", kind: .cli,
                   names: ["Gemini", "Antigravity", "agy", "Google", "谷歌", "Gemini CLI"], binary: "agy",
                   oneShotArguments: ["-p", "{prompt}"], installPage: u("https://antigravity.google/docs/cli/install"),
                   signIn: .browser(arguments: [])),
        AIAppEntry(id: "grok", displayName: "Grok", kind: .cli, names: ["Grok", "xAI", "Grok Build"], binary: "grok",
                   oneShotArguments: ["-p", "{prompt}"], installPage: u("https://docs.grok.com/build/overview.md"),
                   signIn: .browser(arguments: ["login"])),
        AIAppEntry(id: "mistral-vibe", displayName: "Mistral Vibe", kind: .cli, names: ["Mistral", "Vibe", "Mistral Vibe"],
                   binary: "vibe", oneShotArguments: ["--prompt", "{prompt}"],
                   installPage: u("https://github.com/mistralai/mistral-vibe"), signIn: .browser(arguments: [])),
        AIAppEntry(id: "copilot", displayName: "GitHub Copilot", kind: .cli,
                   names: ["GitHub Copilot", "Copilot CLI", "copilot"], binary: "copilot",
                   oneShotArguments: ["-p", "{prompt}", "-s"], installPage: u("https://github.com/github/copilot-cli"),
                   signIn: .browser(arguments: ["login"])),
        AIAppEntry(id: "kimi", displayName: "Kimi", kind: .cli, names: ["Kimi", "Kimi Code", "月之暗面", "Moonshot"],
                   binary: "kimi", oneShotArguments: ["-p", "{prompt}"],
                   installPage: u("https://www.kimi.com/code/docs/en/kimi-code-cli/guides/getting-started"),
                   signIn: .browser(arguments: ["login"])),
        AIAppEntry(id: "qwen", displayName: "Qwen Code", kind: .cli,
                   names: ["Qwen", "Qwen Code", "通义千问", "千问", "通义", "百炼", "Tongyi"], binary: "qwen",
                   oneShotArguments: ["-p", "{prompt}"],
                   installPage: u("https://qwenlm.github.io/qwen-code-docs/en/users/overview"),
                   signIn: .browser(arguments: [])),
        AIAppEntry(id: "codebuddy", displayName: "CodeBuddy", kind: .cli,
                   names: ["CodeBuddy", "WorkBuddy", "混元", "Hunyuan", "腾讯"], binary: "codebuddy",
                   oneShotArguments: ["-p", "{prompt}"], installPage: u("https://www.codebuddy.cn/docs/cli/installation"),
                   signIn: .page(URL(string: "https://www.codebuddy.cn/")!)),
        AIAppEntry(id: "minimax", displayName: "MiniMax", kind: .cli, names: ["MiniMax", "海螺", "mmx"], binary: "mmx",
                   oneShotArguments: ["text", "chat", "--message", "{prompt}", "--output", "text"],
                   installPage: u("https://github.com/MiniMax-AI/cli"), signIn: .none),
        AIAppEntry(id: "doubao-cli", displayName: "豆包 Doubao", kind: .cli,
                   names: ["豆包", "Doubao", "豆包CLI", "Doubao CLI", "字节", "ByteDance"], binary: "doubao",
                   oneShotArguments: ["-p", "{prompt}"],
                   installPage: u("https://www.doubao.com/work/docs/zh-cn/doubao-cli"),
                   signIn: .qrCode(arguments: ["login"])),
        AIAppEntry(id: "kiro", displayName: "Kiro", kind: .cli, names: ["Kiro", "Amazon Q", "Kiro CLI"], binary: "kiro-cli",
                   oneShotArguments: ["chat", "--no-interactive", "{prompt}"], installPage: u("https://kiro.dev/docs/cli/"),
                   signIn: .browser(arguments: ["login"])),
        // Chat apps → the same company's CLI
        AIAppEntry(id: "yuanbao", displayName: "元宝", kind: .chatApp, names: ["元宝", "Yuanbao", "腾讯元宝"],
                   leadsTo: "codebuddy"),
        AIAppEntry(id: "le-chat", displayName: "Le Chat", kind: .chatApp, names: ["Le Chat"], leadsTo: "mistral-vibe"),
        // API-only (OpenAI-compatible)
        AIAppEntry(id: "deepseek", displayName: "DeepSeek", kind: .apiOnly, names: ["DeepSeek", "深度求索"],
                   apiBaseURL: u("https://api.deepseek.com")),
        AIAppEntry(id: "zhipu", displayName: "智谱 GLM", kind: .apiOnly, names: ["智谱", "智谱清言", "GLM", "Zhipu", "ChatGLM"],
                   apiBaseURL: u("https://open.bigmodel.cn/api/paas/v4")),
        AIAppEntry(id: "zai", displayName: "Z.ai", kind: .apiOnly, names: ["Z.ai", "zai"], apiBaseURL: u("https://api.z.ai/api/paas/v4")),
        AIAppEntry(id: "ernie", displayName: "文心一言", kind: .apiOnly, names: ["文心一言", "文心", "千帆", "ERNIE", "百度", "Qianfan"],
                   apiBaseURL: u("https://qianfan.baidubce.com/v2")),
        AIAppEntry(id: "spark", displayName: "讯飞星火", kind: .apiOnly, names: ["讯飞星火", "星火", "讯飞", "Spark", "iFlytek"],
                   apiBaseURL: u("https://spark-api-open.xf-yun.com/v1")),
        AIAppEntry(id: "volcano-ark", displayName: "火山方舟", kind: .apiOnly, names: ["火山方舟", "火山引擎", "Ark", "Volcano"],
                   apiBaseURL: u("https://ark.cn-beijing.volces.com/api/v3")),
        AIAppEntry(id: "perplexity", displayName: "Perplexity", kind: .apiOnly, names: ["Perplexity", "Sonar"],
                   apiBaseURL: u("https://api.perplexity.ai")),
        AIAppEntry(id: "openrouter", displayName: "OpenRouter", kind: .apiOnly, names: ["OpenRouter"],
                   apiBaseURL: u("https://openrouter.ai/api/v1")),
        AIAppEntry(id: "groq", displayName: "Groq", kind: .apiOnly, names: ["Groq"], apiBaseURL: u("https://api.groq.com/openai/v1")),
        AIAppEntry(id: "together", displayName: "Together AI", kind: .apiOnly, names: ["Together", "Together AI"],
                   apiBaseURL: u("https://api.together.ai/v1")),
        AIAppEntry(id: "cohere", displayName: "Cohere", kind: .apiOnly, names: ["Cohere"],
                   apiBaseURL: u("https://api.cohere.ai/compatibility/v1")),
        AIAppEntry(id: "meta-llama", displayName: "Meta Llama", kind: .apiOnly, names: ["Meta AI", "Llama", "Meta"],
                   apiBaseURL: u("https://api.meta.ai/v1")),
        // Runs on this Mac
        AIAppEntry(id: "lm-studio", displayName: "LM Studio", kind: .local, names: ["LM Studio", "lmstudio", "lms"],
                   apiBaseURL: u("http://localhost:1234/v1")),
        AIAppEntry(id: "ollama", displayName: "Ollama", kind: .local, names: ["Ollama"], apiBaseURL: u("http://localhost:11434/v1")),
    ]
}
