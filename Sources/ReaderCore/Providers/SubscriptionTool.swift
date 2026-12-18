import Foundation

/// The three subscription tools AI Reader can run on this Mac (IDEAS §5). Pure data and argument building;
/// running them is `SubscriptionProvider`. Nothing here touches the network.
public enum SubscriptionTool: Sendable, CaseIterable, Equatable {
    case claudeCode, codex, gemini

    /// One question may take this long before the process is stopped.
    public static let questionTimeout: TimeInterval = 180
    /// Above this many bytes of prompt, tools that take it as an argument (agy) are refused: macOS limits arguments.
    static let maxArgumentBytes = 200_000

    public init?(kind: ProviderKind) {
        switch kind {
        case .claudeCode: self = .claudeCode
        case .codexCLI: self = .codex
        case .geminiAgy: self = .gemini
        default: return nil
        }
    }

    public var kind: ProviderKind {
        switch self {
        case .claudeCode: .claudeCode
        case .codex: .codexCLI
        case .gemini: .geminiAgy
        }
    }

    /// First entry is the default (automatic). Claude Code: the `sonnet` alias follows the newest Sonnet the plan
    /// has; the explicit ids stay as overrides. Codex / Gemini: the plan's models, best first.
    public var suggestedModels: [String] {
        switch self {
        case .claudeCode: ["sonnet", ProviderKind.claudeDefaultModel, "claude-opus-5-5", "claude-haiku-5-5"]
        case .codex: ["gpt-5.6-terra", "gpt-6-luna", "gpt-5.6-luna"] // ChatGPT Free plan models
        case .gemini: ["gemini-4-hydrogen-high", "gemini-4-hydrogen-medium", "gemini-4-hydrogen-low"]
        }
    }

    /// The model to try when the plan refuses `model`: the next one in the list (nil for the last one or an id
    /// that isn't in the list).
    public func nextModel(after model: String) -> String? {
        guard let i = suggestedModels.firstIndex(of: model), i + 1 < suggestedModels.count else { return nil }
        return suggestedModels[i + 1]
    }

    // MARK: Recipe (built-in bots are recipes too)

    /// "claudeCode", "codex", "gemini".
    public var recipeID: String {
        switch self {
        case .claudeCode: "claudeCode"
        case .codex: "codex"
        case .gemini: "gemini"
        }
    }

    public init?(recipeID: String) {
        guard let tool = Self.allCases.first(where: { $0.recipeID == recipeID }) else { return nil }
        self = tool
    }

    /// The built-in recipe, for showing what runs. Running a built-in still goes through `makeSpec` (stream-json,
    /// read-only sandbox, plan mode), not through the generic recipe runner.
    public func builtInRecipe(executable: URL?) -> ToolRecipe {
        let arguments: [String]
        let input: ToolRecipe.Input
        switch self {
        case .claudeCode:
            arguments = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--model", "{model}",
                         "--tools", "", "--system-prompt", "…", "--no-session-persistence", "--disable-slash-commands",
                         "--setting-sources", ""]
            input = .stdin
        case .codex:
            arguments = ["exec", "-m", "{model}", "-s", "read-only", "--skip-git-repo-check", "--ephemeral",
                         "--ignore-user-config", "--ignore-rules", "--json", "-C", "<empty folder>", "-"]
            input = .stdin
        case .gemini:
            arguments = ["--model", "{model}", "--mode", "plan", "--output-format", "json", "-p", "{prompt}"]
            input = .argument
        }
        return ToolRecipe(id: recipeID, name: kind.displayName, program: executable?.path ?? binaryName,
                          arguments: arguments, input: input, output: self == .gemini ? .text : .jsonl,
                          textField: nil, models: suggestedModels, enabled: true, source: .builtIn)
    }

    /// A cheap guess whether the tool is signed in: the file each tool keeps after a sign-in. No network, never
    /// runs the tool. Unknown layouts count as signed in (the run itself reports a missing sign-in).
    public func looksSignedIn(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                              fileContains: (String, String) -> Bool = SubscriptionTool.fileContains) -> Bool {
        let h = home.path
        switch self {
        case .claudeCode:
            if fileExists("\(h)/.claude/.credentials.json") { return true }
            let configs = ["\(h)/.claude.json", "\(h)/.claude/.claude.json"].filter(fileExists)
            return configs.contains { fileContains($0, "\"oauthAccount\"") }
        case .codex:
            return fileExists("\(h)/.codex/auth.json")
        case .gemini:
            return fileExists("\(h)/.gemini")
        }
    }

    /// Whether the file at `path` contains `needle` (files over 20 MB count as no).
    public static func fileContains(_ path: String, _ needle: String) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size < 20_000_000,
              let data = FileManager.default.contents(atPath: path) else { return false }
        return data.range(of: Data(needle.utf8)) != nil
    }

    // MARK: Finding the executable

    var binaryName: String {
        switch self {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .gemini: "agy"
        }
    }

    /// Well-known install places (a Mac app's own PATH is short, so PATH alone isn't enough), in order.
    func candidatePaths(home: URL) -> [String] {
        let h = home.path
        switch self {
        case .claudeCode:
            return ["\(h)/.local/bin/claude", "\(h)/.claude/local/claude", "/opt/homebrew/bin/claude",
                    "/usr/local/bin/claude", "\(h)/.npm-global/bin/claude", "\(h)/.bun/bin/claude"]
        case .codex:
            let inApp = "ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            return ["/Applications/\(inApp)", "\(h)/Applications/\(inApp)", "/opt/homebrew/bin/codex",
                    "/usr/local/bin/codex", "\(h)/.local/bin/codex"]
        case .gemini:
            let inApp = "Gemini.app/Contents/Helpers/agy"
            return ["/Applications/\(inApp)", "\(h)/Applications/\(inApp)", "/opt/homebrew/bin/agy",
                    "/usr/local/bin/agy", "\(h)/.local/bin/agy"]
        }
    }

    /// The executable on this Mac, or nil. Cheap (a few stat calls), safe to call from any thread.
    public func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       path: String? = ProcessInfo.processInfo.environment["PATH"],
                       isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        var all = candidatePaths(home: home)
        for dir in (path ?? "").split(separator: ":") where !dir.isEmpty {
            all.append("\(dir)/\(binaryName)")
        }
        return all.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// PATH for the child process: the inherited one plus the usual tool folders.
    public static func searchPath(existing: String?,
                                  home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let extra = ["\(home.path)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home.path)/.npm-global/bin"]
            + NodeLocator.nvmBinFolders(home: home) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>(), out: [String] = []
        for dir in (existing ?? "").split(separator: ":").map(String.init) + extra where !dir.isEmpty && seen.insert(dir).inserted {
            out.append(dir)
        }
        return out.joined(separator: ":")
    }

    // MARK: Prompt

    /// What the tool is told, in plain text. Same pieces for every tool: rules, then the document (when sent whole),
    /// then the conversation ending with the current user message.
    static func conversationText(_ request: ModelRequest) -> String {
        var parts: [String] = []
        if let doc = request.documentBlock, !doc.isEmpty { parts.append(doc) }
        let turns = request.turns
        if turns.count <= 1 {
            parts.append(turns.first?.text ?? request.question)
        } else {
            let earlier = turns.dropLast().map { ($0.role == .user ? "User: " : "Assistant: ") + $0.text }
            parts.append("Conversation so far:\n\n" + earlier.joined(separator: "\n\n"))
            parts.append("Current user message:\n\n" + (turns.last?.text ?? ""))
        }
        return parts.joined(separator: "\n\n")
    }

    /// First lines of every agy prompt: answer in the reply, don't write a plan file.
    static let geminiAnswerRule = "Answer directly in chat, in plain text. Never write a plan or any file.\n\n"

    /// Rules and conversation as one text, for tools with no separate system prompt.
    static func fullPrompt(_ request: ModelRequest) -> String {
        "Follow these instructions exactly.\n\n" + request.system + "\n\n" + conversationText(request)
    }

    /// One stream-json user message line: the pictures (description text, then a base64 PNG block), then the prompt.
    static func claudeCodeImageMessage(_ request: ModelRequest) -> String {
        var blocks: [[String: Any]] = []
        for image in request.images {
            blocks.append(["type": "text", "text": image.description])
            blocks.append(["type": "image",
                           "source": ["type": "base64", "media_type": image.mediaType,
                                      "data": image.png.base64EncodedString()] as [String: Any]])
        }
        blocks.append(["type": "text", "text": conversationText(request)])
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": blocks] as [String: Any]]
        let data = (try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    // MARK: Command

    /// The command for one question. The tool has no file access to the user's data: it runs in `workDirectory`
    /// (an empty folder), and gets only the prompt AI Reader built.
    public func makeSpec(executable: URL, model: String, request: ModelRequest, workDirectory: URL,
                         timeout: TimeInterval = SubscriptionTool.questionTimeout) throws -> SubprocessSpec {
        let model = model.isEmpty ? suggestedModels[0] : model
        switch self {
        case .claudeCode:
            let withImages = !request.images.isEmpty
            // With pictures the prompt goes in as one stream-json user message (`--input-format stream-json`),
            // the only way `claude -p` takes an image; stdin closing ends the run.
            // -p one-shot; stream-json + --verbose + --include-partial-messages = token deltas;
            // --tools "" = no built-in tools; --system-prompt replaces Claude Code's coding prompt;
            // --setting-sources "" and --disable-slash-commands = ignore the user's CLAUDE.md, hooks, skills.
            return SubprocessSpec(
                executable: executable,
                arguments: ["-p"] + (withImages ? ["--input-format", "stream-json"] : [])
                    + ["--output-format", "stream-json", "--verbose", "--include-partial-messages",
                       "--model", model, "--tools", "", "--system-prompt", request.system,
                       "--no-session-persistence", "--disable-slash-commands", "--setting-sources", ""],
                stdin: withImages ? Self.claudeCodeImageMessage(request) : Self.conversationText(request), workingDirectory: workDirectory,
                // An API key in the environment would bill the API instead of the subscription.
                removedEnvironment: ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"], timeout: timeout)
        case .codex:
            // -m always (the config default fails on the free plan); read-only sandbox; empty working root;
            // `-` reads the prompt from stdin; --json = JSONL events.
            // Pictures: `-i <file>` per image, files written in the run's own work folder (deleted with it).
            var imageArgs: [String] = []
            for (index, image) in request.images.enumerated() {
                let file = workDirectory.appendingPathComponent("image-\(index + 1).png")
                try image.png.write(to: file, options: .atomic)
                imageArgs += ["-i", file.path]
            }
            var prompt = Self.fullPrompt(request)
            if !request.images.isEmpty {
                prompt += "\n\nAttached pictures:\n" + request.images.enumerated()
                    .map { "Picture \($0.offset + 1): \($0.element.description)" }.joined(separator: "\n")
            }
            return SubprocessSpec(
                executable: executable,
                arguments: ["exec", "-m", model, "-s", "read-only", "--skip-git-repo-check", "--ephemeral",
                            "--ignore-user-config", "--ignore-rules", "--json"] + imageArgs + ["-C", workDirectory.path, "-"],
                stdin: prompt, workingDirectory: workDirectory, timeout: timeout)
        case .gemini:
            // plan mode = the only mode that can't change files (default and --sandbox both let agy write files in
            // print mode, checked 2026-12-17). Plan mode alone once made agy write implementation_plan.md instead
            // of answering a short prompt, so the prompt says to answer in chat. Never --dangerously-skip-permissions.
            let prompt = Self.geminiAnswerRule + Self.fullPrompt(request)
            guard prompt.utf8.count <= Self.maxArgumentBytes else { throw ReaderError.contextTooLong }
            return SubprocessSpec(
                executable: executable,
                arguments: ["--model", model, "--mode", "plan", "--output-format", "json", "-p", prompt],
                stdin: nil, workingDirectory: workDirectory, timeout: timeout)
        }
    }
}
