import Foundation

// SHARED, FROZEN (Stage 4 Step 0). Contract: specs/stage4-interfaces.md. Runner and store: Worker 2.

/// How to ask a command-line AI tool one question (IDEAS §5 "AI Bot"). Built-in bots (Claude Code, Codex,
/// Gemini) and user-added ones are all recipes. Recipes are JSON files in `ToolRecipe.folder`.
public struct ToolRecipe: Sendable, Equatable, Codable, Identifiable {
    public enum Input: String, Sendable, Codable { case argument, stdin }
    public enum Output: String, Sendable, Codable { case text, jsonl }
    public enum Source: String, Sendable, Codable { case builtIn, agent, manual }

    /// File name without `.json`; stable.
    public var id: String
    public var name: String
    /// Absolute path of the program. Never run through a shell.
    public var program: String
    /// Arguments; `{model}` and `{prompt}` are replaced (each whole argument, never split).
    public var arguments: [String]
    public var input: Input
    public var output: Output
    /// For `.jsonl`: the dotted path of the answer text in each line, e.g. "delta.text".
    public var textField: String?
    /// First is the default; empty = the tool picks.
    public var models: [String]
    /// Agent-written and imported recipes start disabled until the user clicks Enable.
    public var enabled: Bool
    public var source: Source

    public init(id: String, name: String, program: String, arguments: [String], input: Input = .argument,
                output: Output = .text, textField: String? = nil, models: [String] = [], enabled: Bool = false,
                source: Source = .manual) {
        self.id = id
        self.name = name
        self.program = program
        self.arguments = arguments
        self.input = input
        self.output = output
        self.textField = textField
        self.models = models
        self.enabled = enabled
        self.source = source
    }

    /// `~/Library/Application Support/Glossar/Tools/`. Worked out once per launch (no disk I/O on later reads);
    /// recipes left in the old "AI Reader/Tools" from before the rename are merged in once (`migrateRecipes`).
    public static let folder: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let new = support.appendingPathComponent("Glossar/Tools", isDirectory: true)
        migrateRecipes(from: support.appendingPathComponent("AI Reader/Tools", isDirectory: true), to: new)
        return new
    }()

    static let migratedKey = "ToolRecipeFolderMigrated"

    /// Moves every file of `old` that `new` doesn't have yet into `new` (never overwriting), then removes `old` if
    /// it is empty. Runs once: a UserDefaults flag is set once nothing is left behind (or there was nothing to move),
    /// so a failed move is retried at the next launch.
    static func migrateRecipes(from old: URL, to new: URL, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let fm = FileManager.default
        var leftBehind = false
        if let files = try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            try? fm.createDirectory(at: new, withIntermediateDirectories: true)
            for file in files {
                let target = new.appendingPathComponent(file.lastPathComponent)
                guard !fm.fileExists(atPath: target.path) else { continue }  // the new folder's copy wins
                if (try? fm.moveItem(at: file, to: target)) == nil { leftBehind = true }
            }
            if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        }
        if !leftBehind { defaults.set(true, forKey: migratedKey) }
    }
}

/// Whether a bot can be used right now (Settings and the first-launch card show it).
public enum BotStatus: Sendable, Equatable {
    case ready
    case notInstalled
    /// Installed but not signed in; the one-line hint to show.
    case notSignedIn(hint: String)
    case disabled
}

/// Builds a provider for a recipe. Built-ins keep their own runner (SubscriptionProvider); every other recipe
/// runs through `RecipeProvider`. A recipe the user hasn't approved (`RecipeApprovals`) is refused, whatever its
/// own `enabled` says.
public enum ToolRecipeRunner {
    public static func makeProvider(recipe: ToolRecipe, model: String,
                                    approvals: UserDefaults = .standard) throws -> any ModelProvider {
        guard RecipeApprovals.isApproved(recipe, defaults: approvals) else {
            throw ReaderError.other("\(recipe.name) is turned off. Enable it in Settings.")
        }
        return try testProvider(recipe: recipe, model: model)
    }

    /// Same as `makeProvider` but also for a recipe that isn't enabled yet: the Test button in "Add a bot".
    public static func testProvider(recipe: ToolRecipe, model: String,
                                    launcher: any SubprocessLauncher = ProcessRunner()) throws -> any ModelProvider {
        if recipe.source == .builtIn, let tool = SubscriptionTool(recipeID: recipe.id) {
            guard let exe = tool.locate() else { throw ReaderError.toolNotInstalled(tool.kind) }
            return SubscriptionProvider(tool: tool, model: model, executable: exe, launcher: launcher)
        }
        guard recipe.program.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: recipe.program) else {
            throw ReaderError.toolNotLaunchable(recipe.name)
        }
        return RecipeProvider(recipe: recipe, model: model, launcher: launcher)
    }

    /// The test question: "Reply with OK".
    public static let testRequest = ModelRequest(
        system: "Answer in as few words as possible.", turns: [ChatTurn(role: .user, text: "Reply with OK")],
        maxTokens: 64, kind: .ask, question: "Reply with OK", quote: nil)
}
