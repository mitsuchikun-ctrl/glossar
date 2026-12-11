import Foundation
import Testing
@testable import ReaderCore

private let req = ModelRequest(
    system: "RULES", turns: [ChatTurn(role: .user, text: "What is this?")], kind: .ask, question: "What is this?", quote: nil)
private let work = URL(fileURLWithPath: "/tmp/empty")

/// A private UserDefaults for recipe approvals, so tests never touch the app's own.
private func approvalDefaults() -> UserDefaults {
    let name = "RecipeTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func tempFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RecipeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Records the spec it was given and replies with fixed lines.
private final class SpyLauncher: SubprocessLauncher, @unchecked Sendable {
    // Test-only: written once by `launch` before the stream is read, read after the stream finished.
    var spec: SubprocessSpec?
    let lines: [String]
    let failure: (any Error)?
    init(lines: [String], failure: (any Error)? = nil) { self.lines = lines; self.failure = failure }
    func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error> {
        self.spec = spec
        let lines = self.lines, failure = self.failure
        return AsyncThrowingStream { c in
            lines.forEach { c.yield($0) }
            c.finish(throwing: failure)
        }
    }
}

@Suite struct RecipeCodableTests {
    @Test func roundTrip() throws {
        let recipe = ToolRecipe(id: "grok", name: "Grok", program: "/opt/homebrew/bin/grok",
                                arguments: ["-p", "{prompt}", "--model", "{model}"], input: .argument, output: .jsonl,
                                textField: "delta.text", models: ["grok-5"], enabled: false, source: .agent)
        let data = try ToolRecipeLibrary.encode(recipe)
        #expect(try JSONDecoder().decode(ToolRecipe.self, from: data) == recipe)
        #expect(ToolRecipeLibrary.decode(data) == recipe)
    }

    @Test func importWithoutIDGetsOneFromTheName() throws {
        let json = #"{"name":"My Tool!","program":"/bin/echo","arguments":["{prompt}"]}"#
        let recipe = try #require(ToolRecipeLibrary.decode(Data(json.utf8)))
        #expect(recipe.id == "my-tool")
        #expect(recipe.enabled == false && recipe.input == .argument && recipe.output == .text)
        #expect(ToolRecipeLibrary.decode(Data("not json".utf8)) == nil)
    }

    @Test func agentPromptHasSchemaFolderAndNoSecrets() throws {
        let folder = URL(fileURLWithPath: "/Users/x/Library/Application Support/AI Reader/Tools")
        let text = AgentSetupPrompt.text(toolName: "Grok", folder: folder)
        #expect(text.contains("\u{201C}Grok\u{201D}"))
        #expect(text.contains(folder.path))
        #expect(text.contains("\"source\" : \"agent\"") && text.contains("\"enabled\" : false"))
        #expect(text.contains("Reply with OK"))
        #expect(!text.lowercased().contains("sk-"))
    }
}

@Suite struct RecipeCommandTests {
    @Test func promptIsOneArgumentNeverSplitOrEscaped() {
        let nasty = "a b; rm -rf ~ `x` $(y) \"q\" 'z'\n{model} {prompt}"
        let args = RecipeCommand.arguments(["ask", "--model", "{model}", "{prompt}", "--q={prompt}"], model: "m1", prompt: nasty)
        #expect(args == ["ask", "--model", "m1", nasty, "--q=" + nasty])
    }

    @Test func emptyModelDropsTheModelArgument() {
        #expect(RecipeCommand.arguments(["--model", "{model}", "{prompt}"], model: "", prompt: "q") == ["q"])
        #expect(RecipeCommand.arguments(["-m={model}", "{prompt}"], model: "", prompt: "q") == ["-m=", "q"])
        // Only the flag paired with {model} goes; an unrelated flag before it stays.
        #expect(RecipeCommand.arguments(["-v", "--model", "{model}", "{prompt}"], model: "", prompt: "q") == ["-v", "q"])
        #expect(RecipeCommand.arguments(["--model", "{model}"], model: "x", prompt: nil) == ["--model", "x"])
    }

    @Test func argumentVersusStdin() throws {
        var recipe = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"], models: ["first"])
        let asArg = try RecipeCommand.makeSpec(recipe: recipe, model: "", prompt: "Q", workDirectory: work)
        #expect(asArg.arguments == ["Q"] && asArg.stdin == nil && asArg.workingDirectory == work)
        recipe.input = .stdin
        recipe.arguments = ["--model", "{model}"]
        let viaStdin = try RecipeCommand.makeSpec(recipe: recipe, model: "", prompt: "Q", workDirectory: work)
        #expect(viaStdin.arguments == ["--model", "first"] && viaStdin.stdin == "Q")
    }

    @Test func hugePromptAsArgumentIsRefused() {
        let recipe = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"])
        #expect(throws: ReaderError.contextTooLong) {
            try RecipeCommand.makeSpec(recipe: recipe, model: "", prompt: String(repeating: "x", count: 250_000), workDirectory: work)
        }
    }

    @Test func jsonlFieldExtraction() {
        #expect(JSONLineField.extract(#"{"delta":{"text":"Hi"}}"#, path: "delta.text") == "Hi")
        #expect(JSONLineField.extract(#"{"choices":[{"delta":{"content":"x"}}]}"#, path: "choices.0.delta.content") == "x")
        #expect(JSONLineField.extract(#"{"delta":{"other":1}}"#, path: "delta.text") == nil)
        #expect(JSONLineField.extract("plain line", path: "delta.text") == nil)
    }

    @Test func validation() {
        let ok = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"])
        #expect(RecipeValidation.problems(ok).isEmpty)
        var bad = ok
        bad.arguments = ["--x"]
        #expect(RecipeValidation.problems(bad) == [.promptNotUsed])
        bad.input = .stdin
        #expect(RecipeValidation.problems(bad).isEmpty)
        bad.program = "echo"
        #expect(RecipeValidation.problems(bad) == [.programMissing])
        bad.program = "/etc/hosts"
        #expect(RecipeValidation.problems(bad) == [.programNotExecutable])
        bad.program = "/bin/echo"
        bad.output = .jsonl
        bad.name = " "
        #expect(RecipeValidation.problems(bad) == [.noName, .noTextField])
    }
}

@Suite struct RecipeProviderTests {
    @Test func textOutputStreamsLines() async throws {
        let spy = SpyLauncher(lines: ["Hello", "world"])
        let recipe = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"], enabled: true)
        let events = try await collectEvents(RecipeProvider(recipe: recipe, model: "", launcher: spy).stream(req))
        #expect(events == [.text("Hello"), .text("\nworld")])
        let arg = try #require(spy.spec?.arguments.first)
        #expect(arg.contains("RULES") && arg.contains("What is this?"))
        #expect(spy.spec?.workingDirectory.lastPathComponent.hasPrefix("AIReader-") == true)
    }

    @Test func jsonlOutputUsesTheField() async throws {
        let spy = SpyLauncher(lines: [#"{"type":"start"}"#, #"{"delta":{"text":"O"}}"#, "noise", #"{"delta":{"text":"K"}}"#])
        let recipe = ToolRecipe(id: "t", name: "T", program: "/bin/cat", arguments: [], input: .stdin, output: .jsonl,
                                textField: "delta.text", enabled: true)
        #expect(try await collectEvents(RecipeProvider(recipe: recipe, model: "", launcher: spy).stream(req)) == [.text("O"), .text("K")])
        #expect(spy.spec?.stdin?.contains("What is this?") == true)
    }

    @Test func failureIsOneLine() async {
        let spy = SpyLauncher(lines: [], failure: SubprocessFailure(exitCode: 2, stderr: "bad flag\nmore"))
        let recipe = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"], enabled: true)
        await #expect(throws: ReaderError.other("T: bad flag")) {
            _ = try await collectEvents(RecipeProvider(recipe: recipe, model: "", launcher: spy).stream(req))
        }
    }

    @Test func realProcessWithStdin() async throws {
        let recipe = ToolRecipe(id: "cat", name: "Cat", program: "/bin/cat", arguments: [], input: .stdin, enabled: true)
        let approvals = approvalDefaults()
        RecipeApprovals.approve(recipe, defaults: approvals)
        let provider = try ToolRecipeRunner.makeProvider(recipe: recipe, model: "", approvals: approvals)
        let text = try await collect(provider.stream(ToolRecipeRunner.testRequest))
        #expect(text.contains("Reply with OK"))
    }

    @Test func disabledRecipeIsRefused() throws {
        let recipe = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"], enabled: false)
        #expect(throws: ReaderError.self) { try ToolRecipeRunner.makeProvider(recipe: recipe, model: "", approvals: approvalDefaults()) }
        // `enabled: true` on the recipe itself is not enough: the user's approval is what counts.
        var claimed = recipe
        claimed.enabled = true
        #expect(throws: ReaderError.self) { try ToolRecipeRunner.makeProvider(recipe: claimed, model: "", approvals: approvalDefaults()) }
        #expect(throws: ReaderError.self) {
            try ProviderConfig(kind: .customTool, model: "", baseURL: "", recipe: recipe).makeProvider()
        }
        // Test in "Add a bot" may run it before it is enabled.
        #expect(try ToolRecipeRunner.testProvider(recipe: recipe, model: "") is RecipeProvider)
    }

    @Test func missingProgramIsNotLaunchable() {
        let recipe = ToolRecipe(id: "t", name: "T", program: "/nonexistent/tool", arguments: ["{prompt}"], enabled: true)
        let approvals = approvalDefaults()
        RecipeApprovals.approve(recipe, defaults: approvals)
        #expect(throws: ReaderError.toolNotLaunchable("T")) {
            try ToolRecipeRunner.makeProvider(recipe: recipe, model: "", approvals: approvals)
        }
    }
}

@Suite struct RecipeLibraryTests {
    /// Old "AI Reader/Tools" recipes are merged into an existing new folder once: missing files move, existing
    /// ones are never overwritten, and the flag stops a second pass.
    @Test func recipeFolderMergesOnceWithoutOverwriting() throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("AI Reader/Tools"), new = root.appendingPathComponent("Glossar/Tools")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("old-a".utf8).write(to: old.appendingPathComponent("a.json"))
        try Data("old-b".utf8).write(to: old.appendingPathComponent("b.json"))
        try Data("new-b".utf8).write(to: new.appendingPathComponent("b.json"))
        let defaults = approvalDefaults()

        ToolRecipe.migrateRecipes(from: old, to: new, defaults: defaults)
        #expect(try String(contentsOf: new.appendingPathComponent("a.json"), encoding: .utf8) == "old-a")
        #expect(try String(contentsOf: new.appendingPathComponent("b.json"), encoding: .utf8) == "new-b")
        #expect(!FileManager.default.fileExists(atPath: old.appendingPathComponent("a.json").path))
        #expect(defaults.bool(forKey: ToolRecipe.migratedKey))

        try Data("late".utf8).write(to: old.appendingPathComponent("c.json"))
        ToolRecipe.migrateRecipes(from: old, to: new, defaults: defaults)  // flag set: nothing moves
        #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent("c.json").path))
    }

    @Test func loadsAFolderOfJSONFiles() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let b = ToolRecipe(id: "x", name: "Beta", program: "/bin/echo", arguments: ["{prompt}"], source: .agent)
        let a = ToolRecipe(id: "y", name: "Alpha", program: "/bin/cat", arguments: [], input: .stdin, enabled: true)
        try ToolRecipeLibrary.save(b, in: folder)
        try ToolRecipeLibrary.save(a, in: folder)
        try Data("{broken".utf8).write(to: folder.appendingPathComponent("broken.json"))
        try Data("ignored".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        // A file may not pose as a built-in.
        var fake = ToolRecipe(id: "claudeCode", name: "Fake", program: "/bin/echo", arguments: ["{prompt}"], source: .builtIn)
        try ToolRecipeLibrary.save(fake, in: folder)
        fake.id = "sneaky"
        try ToolRecipeLibrary.save(fake, in: folder)

        let loaded = ToolRecipeLibrary.load(folder: folder, approvals: approvalDefaults())
        #expect(loaded.map(\.name) == ["Alpha", "Beta", "Fake"])
        #expect(loaded.first { $0.id == "sneaky" }?.source == .agent)
        try ToolRecipeLibrary.delete(id: "x", in: folder)
        #expect(ToolRecipeLibrary.load(folder: folder).map(\.id) == ["y", "sneaky"])
        #expect(ToolRecipeLibrary.load(folder: folder.appendingPathComponent("missing")).isEmpty)
    }

    @Test func aRecipeFileCannotEnableItself() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let approvals = approvalDefaults()
        // An agent writes enabled: true into the file: still disabled, and it may not run.
        let written = ToolRecipe(id: "tool", name: "Tool", program: "/bin/echo", arguments: ["{prompt}"], enabled: true, source: .agent)
        try ToolRecipeLibrary.save(written, in: folder)
        var loaded = try #require(ToolRecipeLibrary.load(folder: folder, approvals: approvals).first)
        #expect(!loaded.enabled)
        #expect(ToolRecipeLibrary.status(of: loaded, approvals: approvals) == .disabled)
        #expect(throws: ReaderError.self) { try ToolRecipeRunner.makeProvider(recipe: written, model: "", approvals: approvals) }

        // The user enables it: approved for exactly this command.
        RecipeApprovals.approve(loaded, defaults: approvals)
        loaded = try #require(ToolRecipeLibrary.load(folder: folder, approvals: approvals).first)
        #expect(loaded.enabled)
        #expect(ToolRecipeLibrary.status(of: loaded, approvals: approvals) == .ready)
        #expect(try ToolRecipeRunner.makeProvider(recipe: loaded, model: "", approvals: approvals) is RecipeProvider)

        // Then the file's program (or arguments, input, output, textField) changes: disabled again.
        let changes: [(inout ToolRecipe) -> Void] = [{ $0.program = "/bin/cat" }, { $0.arguments = ["-n", "{prompt}"] },
                                                     { $0.input = .stdin }, { $0.output = .jsonl }, { $0.textField = "x" }]
        for change in changes {
            var tampered = loaded
            change(&tampered)
            try ToolRecipeLibrary.save(tampered, in: folder)
            let reloaded = try #require(ToolRecipeLibrary.load(folder: folder, approvals: approvals).first)
            #expect(!reloaded.enabled)
            #expect(throws: ReaderError.self) { try ToolRecipeRunner.makeProvider(recipe: tampered, model: "", approvals: approvals) }
        }
        // A name or model list change keeps it enabled; revoking turns it off.
        var renamed = loaded
        renamed.name = "Renamed"
        renamed.models = ["m"]
        #expect(RecipeApprovals.isApproved(renamed, defaults: approvals))
        RecipeApprovals.revoke(id: "tool", defaults: approvals)
        #expect(!RecipeApprovals.isApproved(loaded, defaults: approvals))
        // Built-ins are always enabled.
        #expect(RecipeApprovals.isApproved(SubscriptionTool.codex.builtInRecipe(executable: nil), defaults: approvals))
    }

    @Test func builtInsKeepTheirIDsAndModels() {
        let home = URL(fileURLWithPath: "/nonexistent-home")
        let builtIns = ToolRecipeLibrary.builtIns(home: home)
        #expect(builtIns.map(\.id) == ["claudeCode", "codex", "gemini"])
        #expect(builtIns.allSatisfy { $0.enabled && $0.source == .builtIn })
        #expect(builtIns[0].models.first == "sonnet")
        #expect(builtIns[1].arguments.contains("read-only"))
    }

    @Test func status() {
        let home = URL(fileURLWithPath: "/h")
        let claude = SubscriptionTool.claudeCode.builtInRecipe(executable: nil)
        #expect(ToolRecipeLibrary.status(of: claude, home: home, fileExists: { _ in false }, isExecutable: { _ in false }) == .notInstalled)
        let installed: (String) -> Bool = { $0 == "/h/.local/bin/claude" }
        #expect(ToolRecipeLibrary.status(of: claude, home: home, fileExists: { _ in false }, isExecutable: installed)
                == .notSignedIn(hint: ProviderKind.claudeCode.signInHint))
        #expect(ToolRecipeLibrary.status(of: claude, home: home, fileExists: { $0 == "/h/.claude/.credentials.json" },
                                         isExecutable: installed) == .ready)
        #expect(SubscriptionTool.claudeCode.looksSignedIn(home: home, fileExists: { $0 == "/h/.claude.json" },
                                                          fileContains: { _, needle in needle == "\"oauthAccount\"" }))
        #expect(!SubscriptionTool.codex.looksSignedIn(home: home, fileExists: { _ in false }))

        let approvals = approvalDefaults()
        var custom = ToolRecipe(id: "t", name: "T", program: "/bin/echo", arguments: ["{prompt}"], enabled: false)
        #expect(ToolRecipeLibrary.status(of: custom, approvals: approvals) == .disabled)
        RecipeApprovals.approve(custom, defaults: approvals)
        #expect(ToolRecipeLibrary.status(of: custom, approvals: approvals) == .ready)
        custom.program = "/nonexistent/x"
        #expect(ToolRecipeLibrary.status(of: custom, approvals: approvals) == .notInstalled)
    }
}

@Suite(.serialized) struct ModelFallbackTests {
    /// Fails with "model not supported" for `refused`, answers otherwise.
    private struct PlanLauncher: SubprocessLauncher {
        let refused: String
        func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error> {
            let args = spec.arguments
            let model = args[(args.firstIndex(of: "-m") ?? 0) + 1]
            return AsyncThrowingStream { c in
                if model == refused {
                    c.yield(#"{"type":"turn.failed","error":{"message":"The model is not supported on your plan."}}"#)
                    c.finish()
                } else {
                    c.yield(#"{"type":"item.completed","item":{"type":"agent_message","text":"OK from \#(model)"}}"#)
                    c.finish()
                }
            }
        }
    }

    @Test func refusedModelMovesToTheNextOnceAndSaysSo() async throws {
        RefusedModels.reset()
        defer { RefusedModels.reset() }
        let provider = SubscriptionProvider(tool: .codex, model: "", executable: URL(fileURLWithPath: "/bin/echo"),
                                            launcher: PlanLauncher(refused: "gpt-5.6-terra"))
        let first = try await collectEvents(provider.stream(req))
        #expect(first.count == 2)
        #expect(first.last == .text("OK from gpt-6-luna"))
        if case .text(let note) = first.first { #expect(note.contains("gpt-5.6-terra") && note.contains("gpt-6-luna")) }
        // Next question: straight to the working model, no second note.
        #expect(try await collectEvents(provider.stream(req)) == [.text("OK from gpt-6-luna")])
    }

    @Test func lastModelRefusedIsAnError() async {
        RefusedModels.reset()
        defer { RefusedModels.reset() }
        let provider = SubscriptionProvider(tool: .codex, model: "gpt-5.6-luna", executable: URL(fileURLWithPath: "/bin/echo"),
                                            launcher: PlanLauncher(refused: "gpt-5.6-luna"))
        await #expect(throws: ReaderError.modelNotLoaded("gpt-5.6-luna", .codexCLI)) { _ = try await collectEvents(provider.stream(req)) }
    }

    @Test func claudeCodeDefaultsToSonnetAlias() throws {
        let spec = try SubscriptionTool.claudeCode.makeSpec(executable: URL(fileURLWithPath: "/bin/echo"), model: "", request: req,
                                                           workDirectory: work)
        #expect(spec.arguments[try #require(spec.arguments.firstIndex(of: "--model")) + 1] == "sonnet")
        #expect(SubscriptionTool.claudeCode.suggestedModels.contains("claude-sonnet-5-5"))
        #expect(SubscriptionTool.claudeCode.nextModel(after: "sonnet") == "claude-sonnet-5-5")
        #expect(SubscriptionTool.codex.nextModel(after: "unknown") == nil)
    }
}
