import CryptoKit
import Foundation

// OWNER: Stage 4 Worker 2. The file side of `ToolRecipeStore` (AIReader), here so it can be unit-tested.

/// Built-in recipes plus the JSON recipes in a folder. No network, no running any tool.
public enum ToolRecipeLibrary {
    /// Claude Code, Codex, Gemini, in that order (ids "claudeCode", "codex", "gemini").
    public static func builtIns(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ToolRecipe] {
        SubscriptionTool.allCases.map { $0.builtInRecipe(executable: $0.locate(home: home)) }
    }

    /// Every `*.json` recipe in `folder`, by name. Files that don't decode are skipped; a file may not take a
    /// built-in's id or claim to be built in. The id is always the file name. The file's own `enabled` is ignored:
    /// a recipe is enabled only if the user approved exactly this command (`RecipeApprovals`).
    public static func load(folder: URL, approvals: UserDefaults = .standard) -> [ToolRecipe] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let reserved = Set(SubscriptionTool.allCases.map(\.recipeID))
        var out: [ToolRecipe] = []
        for file in files where file.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: file), var recipe = decode(data) else { continue }
            recipe.id = file.deletingPathExtension().lastPathComponent
            guard !reserved.contains(recipe.id) else { continue }
            if recipe.source == .builtIn { recipe.source = .agent }
            recipe.enabled = RecipeApprovals.isApproved(recipe, defaults: approvals)
            out.append(recipe)
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A recipe from JSON text (Import recipe). `id` may be left out; then it comes from the name.
    public static func decode(_ data: Data) -> ToolRecipe? {
        if let recipe = try? JSONDecoder().decode(ToolRecipe.self, from: data) { return recipe }
        // Without an id: add one made from the name.
        guard var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any], dict["id"] == nil,
              let name = dict["name"] as? String else { return nil }
        dict["id"] = RecipeValidation.makeID(from: name)
        if dict["input"] == nil { dict["input"] = "argument" }
        if dict["output"] == nil { dict["output"] = "text" }
        if dict["models"] == nil { dict["models"] = [String]() }
        if dict["enabled"] == nil { dict["enabled"] = false }
        if dict["source"] == nil { dict["source"] = "manual" }
        guard let again = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(ToolRecipe.self, from: again)
    }

    public static func encode(_ recipe: ToolRecipe) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(recipe)
    }

    /// Writes `<folder>/<id>.json` atomically, creating the folder if needed.
    public static func save(_ recipe: ToolRecipe, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encode(recipe).write(to: folder.appendingPathComponent("\(recipe.id).json"), options: .atomic)
    }

    public static func delete(id: String, in folder: URL) throws {
        let file = folder.appendingPathComponent("\(id).json")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    /// Ready / not installed / not signed in / disabled. A few file checks; never runs the tool.
    public static func status(of recipe: ToolRecipe, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                              approvals: UserDefaults = .standard) -> BotStatus {
        if let tool = SubscriptionTool(recipeID: recipe.id), recipe.source == .builtIn {
            guard tool.locate(home: home, isExecutable: isExecutable) != nil else { return .notInstalled }
            return tool.looksSignedIn(home: home, fileExists: fileExists) ? .ready : .notSignedIn(hint: tool.kind.signInHint)
        }
        guard recipe.program.hasPrefix("/"), isExecutable(recipe.program) else { return .notInstalled }
        return RecipeApprovals.isApproved(recipe, defaults: approvals) ? .ready : .disabled
    }
}

/// Which custom recipes the user enabled, kept OUTSIDE the recipes folder (UserDefaults) so a recipe file can never
/// enable itself: id → SHA-256 of the command (program, arguments, input, output, textField). Changing any of those
/// in the file afterwards makes the hash differ, so the recipe is disabled again until the user re-enables it.
/// Built-ins are always enabled.
public enum RecipeApprovals {
    static let key = "approvedToolRecipes"

    public static func fingerprint(_ recipe: ToolRecipe) -> String {
        // JSON of a fixed-order array: unambiguous (no separator tricks) and stable.
        let parts: [String] = [recipe.program, recipe.input.rawValue, recipe.output.rawValue, recipe.textField ?? "\u{0}"]
            + recipe.arguments
        let data = (try? JSONSerialization.data(withJSONObject: parts, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func isApproved(_ recipe: ToolRecipe, defaults: UserDefaults = .standard) -> Bool {
        if recipe.source == .builtIn, SubscriptionTool(recipeID: recipe.id) != nil { return true }
        let records = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return records[recipe.id] == fingerprint(recipe)
    }

    /// The user clicked Enable: approve exactly this command.
    public static func approve(_ recipe: ToolRecipe, defaults: UserDefaults = .standard) {
        var records = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        records[recipe.id] = fingerprint(recipe)
        defaults.set(records, forKey: key)
    }

    public static func revoke(id: String, defaults: UserDefaults = .standard) {
        var records = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        guard records.removeValue(forKey: id) != nil else { return }
        defaults.set(records, forKey: key)
    }
}

/// "Set up with your AI agent": the prompt the user pastes into their own agent (Claude Code, Codex…). It holds
/// no document text, keys or passwords: only the tool's name, the recipe shape and the folder.
public enum AgentSetupPrompt {
    public static let example = ToolRecipe(
        id: "mytool", name: "My Tool", program: "/opt/homebrew/bin/mytool",
        arguments: ["ask", "--model", "{model}", "--no-tools", "{prompt}"], input: .argument, output: .text,
        textField: nil, models: ["mytool-large"], enabled: false, source: .agent)

    public static func text(toolName: String, folder: URL = ToolRecipe.folder) -> String {
        let name = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        let tool = name.isEmpty ? "the tool I name in my next message" : "\u{201C}\(name)\u{201D}"
        let exampleJSON = (try? ToolRecipeLibrary.encode(example)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return """
        Please help me connect a command-line AI tool to Glossar, a reading app on this Mac. The tool: \(tool).

        Work step by step:
        1. Find the tool on this Mac (PATH, /opt/homebrew/bin, /usr/local/bin, ~/.local/bin, and inside apps in /Applications). Note its absolute path.
        2. If it isn't installed, show me the official install command from the tool's own documentation and wait for my OK before installing anything.
        3. If it needs a sign-in, tell me how to sign in and wait until I say I'm done. Never ask me for passwords or API keys, and don't read or copy any credentials.
        4. Find a command that asks the tool ONE question and exits when done: non-interactive, read-only (no file edits, no shell commands; turn the tool's own tools off if it can), no saved session. Streaming plain text or JSON lines is best.
        5. Test it with the question "Reply with OK" and check that the answer contains OK.
        6. Save a recipe as a JSON file in this folder (create it if needed):
           \(folder.path)/<short-id>.json
           Use exactly this shape:
        \(exampleJSON)
           Rules:
           - "program": the absolute path of the program. It runs without a shell.
           - "arguments": a list, one item per argument. No shell syntax (no pipes, quotes, redirects or variables).
           - Put "{prompt}" as one whole argument where the question goes and set "input" to "argument", or leave "{prompt}" out and set "input" to "stdin" to send the question on standard input.
           - Put "{model}" where a model name goes; "models" lists the models to offer, first is the default. Use [] if the tool picks its own.
           - "output": "text" for a plain-text answer, or "jsonl" for one JSON object per line, with "textField" the dotted path to the answer text in each line (for example "delta.text").
           - Always "source": "agent" and "enabled": false. I will test and enable it in Glossar myself.
        7. Tell me the file you saved, the program and arguments, and what the test replied.
        """
    }
}
