import AppKit
import ReaderCore
import SwiftUI

// SHARED SIGNATURE (Stage 4 Step 0), implementation: Worker 2. Worker 1 presents it from Settings → AI Bot.

/// "Add a bot…": Set up with your AI agent (copy prompt), Import recipe, Custom tool (with Test).
/// Nothing here runs a tool until the user clicks Test, and nothing is used until they click Enable.
struct AddBotSheet: View {
    /// Called with the recipe the user enabled (Worker 1 then selects it).
    var onEnabled: (ToolRecipe) -> Void = { _ in }

    enum Mode: Hashable { case agent, importJSON, custom }

    @State private var mode: Mode = .agent
    @State private var store = ToolRecipeStore.shared
    @State private var tester = RecipeTester()
    /// Custom recipes present when the sheet opened; anything else is "new".
    @State private var knownAtOpen: Set<String>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("Add a Bot")).font(.headline)
            Picker(L10n.tr("Add with"), selection: $mode) {
                Text(L10n.tr("Agent")).tag(Mode.agent)
                Text(L10n.tr("Import")).tag(Mode.importJSON)
                Text(L10n.tr("Custom")).tag(Mode.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // The Settings window is short; a tall pane (Custom) scrolls so Test and Save stay reachable.
            ViewThatFits(in: .vertical) {
                pane
                ScrollView { pane.padding(.trailing, 12) }.frame(height: 300)
            }

            HStack {
                Spacer()
                Button(L10n.tr("Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            await store.reload()
            if knownAtOpen == nil { knownAtOpen = Set(store.bots.filter { $0.source != .builtIn }.map(\.id)) }
        }
        .onDisappear { tester.cancelAll() }
    }

    @ViewBuilder
    private var pane: some View {
        switch mode {
        case .agent: AgentSetupPane(pending: pending, tester: tester, enable: enable)
        case .importJSON: ImportRecipePane(tester: tester, enable: enable)
        case .custom: CustomToolPane(tester: tester, enable: enable)
        }
    }

    /// Recipes waiting for the user: written by an agent and not enabled yet, or new since the sheet opened.
    private var pending: [ToolRecipe] {
        store.bots.filter { r in
            r.source != .builtIn && (!r.enabled || !(knownAtOpen ?? []).contains(r.id))
        }
    }

    private func enable(_ recipe: ToolRecipe) {
        var recipe = recipe
        recipe.enabled = true
        do {
            try store.save(recipe)
            onEnabled(recipe)
            dismiss()
        } catch {
            tester.results[recipe.id] = .failed(L10n.tr("Couldn't save the recipe."))
        }
    }
}

// MARK: - Set up with your AI agent

private struct AgentSetupPane: View {
    let pending: [ToolRecipe]
    let tester: RecipeTester
    let enable: (ToolRecipe) -> Void
    @State private var toolName = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(L10n.tr("Tool name, e.g. Grok"), text: $toolName)
                Button(copied ? L10n.tr("Copied") : L10n.tr("Copy Prompt")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AgentSetupPrompt.text(toolName: toolName), forType: .string)
                    copied = true
                }
                .keyboardShortcut(.defaultAction)
            }
            .onChange(of: toolName) { copied = false }
            Text(L10n.tr("Paste the prompt into your AI agent."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            if pending.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("Waiting for a recipe…")).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("Show Folder")) { NSWorkspace.shared.open(ToolRecipeStore.shared.folder) }
                        .actionLink()
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(pending) { recipe in RecipeCard(recipe: recipe, tester: tester, enable: enable) }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
    }
}

// MARK: - Import recipe

private struct ImportRecipePane: View {
    let tester: RecipeTester
    let enable: (ToolRecipe) -> Void
    @State private var json = ""
    @State private var imported: ToolRecipe?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Paste a recipe your agent printed. It's saved turned off until you enable it."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $json)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 120)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                .accessibilityLabel(L10n.tr("Recipe JSON"))
            HStack {
                if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                Spacer()
                Button(L10n.tr("Import")) { importRecipe() }
                    .disabled(json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let imported, let current = ToolRecipeStore.shared.recipe(id: imported.id) {
                RecipeCard(recipe: current, tester: tester, enable: enable)
            }
        }
    }

    private func importRecipe() {
        guard var recipe = ToolRecipeLibrary.decode(Data(json.utf8)) else {
            problem = L10n.tr("This isn't a recipe. Check the JSON.")
            return
        }
        let store = ToolRecipeStore.shared
        if store.recipe(id: recipe.id) != nil || SubscriptionTool(recipeID: recipe.id) != nil || recipe.id.isEmpty
            || recipe.id.contains("/") {
            recipe.id = store.freeID(for: recipe.name)
        }
        recipe.enabled = false
        if recipe.source == .builtIn { recipe.source = .manual }
        do {
            try store.save(recipe)
            imported = recipe
            problem = nil
        } catch {
            problem = L10n.tr("Couldn't save the recipe.")
        }
    }
}

// MARK: - Custom tool

private struct CustomToolPane: View {
    let tester: RecipeTester
    let enable: (ToolRecipe) -> Void
    @State private var name = ""
    @State private var program = ""
    @State private var arguments = "{prompt}"
    @State private var input: ToolRecipe.Input = .argument
    @State private var output: ToolRecipe.Output = .text
    @State private var textField = ""
    @State private var models = ""
    /// A stable id for Test results while the form is edited.
    @State private var draftID = "draft-\(UUID().uuidString)"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                TextField(L10n.tr("Name"), text: $name)
                HStack {
                    TextField(L10n.tr("Program"), text: $program, prompt: Text(verbatim: "/opt/homebrew/bin/tool"))
                    Button(L10n.tr("Choose…")) { chooseProgram() }
                }
                LabeledContent(L10n.tr("Arguments")) {
                    TextEditor(text: $arguments)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                        .accessibilityLabel(L10n.tr("Arguments, one per line"))
                }
                Text(L10n.tr("One per line. {prompt} is the question, {model} the model."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(L10n.tr("Question"), selection: $input) {
                    Text(L10n.tr("As {prompt} argument")).tag(ToolRecipe.Input.argument)
                    Text(L10n.tr("On standard input")).tag(ToolRecipe.Input.stdin)
                }
                Picker(L10n.tr("Answer"), selection: $output) {
                    Text(L10n.tr("Plain text")).tag(ToolRecipe.Output.text)
                    Text(L10n.tr("JSON lines")).tag(ToolRecipe.Output.jsonl)
                }
                if output == .jsonl {
                    TextField(L10n.tr("Text field"), text: $textField, prompt: Text(verbatim: "delta.text"))
                }
                TextField(L10n.tr("Models"), text: $models, prompt: Text(L10n.tr("Optional, comma-separated")))
            }
            .formStyle(.columns)

            RecipeCard(recipe: draft, tester: tester, enable: enable, saveTitle: L10n.tr("Save & Enable"), showsHeader: false)
        }
    }

    private var draft: ToolRecipe {
        let args = arguments.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let modelList = models.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        return ToolRecipe(id: trimmedName.isEmpty ? draftID : ToolRecipeStore.shared.freeID(for: trimmedName),
                          name: trimmedName, program: program.trimmingCharacters(in: .whitespaces), arguments: args,
                          input: input, output: output, textField: output == .jsonl ? textField : nil,
                          models: modelList, enabled: false, source: .manual)
    }

    private func chooseProgram() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url { program = url.path }
    }
}

// MARK: - Recipe card: what will run, Test, Enable

private struct RecipeCard: View {
    let recipe: ToolRecipe
    let tester: RecipeTester
    let enable: (ToolRecipe) -> Void
    var saveTitle = L10n.tr("Enable")
    var showsHeader = true

    var body: some View {
        let problems = RecipeValidation.problems(recipe)
        VStack(alignment: .leading, spacing: 8) {
            if showsHeader {
                HStack {
                    Text(recipe.name.isEmpty ? recipe.id : recipe.name).font(.body.weight(.semibold))
                    Spacer()
                    Button {
                        try? ToolRecipeStore.shared.delete(id: recipe.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("Delete Recipe"))
                    .accessibilityLabel(L10n.tr("Delete Recipe"))
                }
            }
            Text(L10n.tr("Will run:")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: Self.commandLine(recipe))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(recipe.input == .stdin ? L10n.tr("The question goes in on standard input.")
                                        : L10n.tr("The question goes in as one argument."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(problems, id: \.self) { problem in
                Text(Self.message(problem)).font(.caption).foregroundStyle(.orange)
            }
            Text(L10n.tr("This program gets the text you ask about. Use tools you trust."))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                testResult
                Spacer()
                Button(L10n.tr("Test")) { tester.test(recipe) }
                    .disabled(!problems.isEmpty || tester.results[recipe.id] == .running)
                Button(saveTitle) { enable(recipe) }
                    .disabled(!problems.isEmpty)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var testResult: some View {
        switch tester.results[recipe.id] {
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("Asking \u{201C}Reply with OK\u{201D}…")).font(.caption).foregroundStyle(.secondary)
            }
        case .replied(let text, let ok):
            Label(ok ? L10n.tr("Works. It replied: %@", text) : L10n.tr("It replied: %@", text),
                  systemImage: ok ? "checkmark.circle" : "questionmark.circle")
                .font(.caption).lineLimit(2)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.orange).lineLimit(3)
        case nil:
            EmptyView()
        }
    }

    /// The program and arguments as the user would read them; arguments with spaces (or empty) in quotes.
    static func commandLine(_ recipe: ToolRecipe) -> String {
        ([recipe.program.isEmpty ? "?" : recipe.program] + recipe.arguments.map { arg in
            arg.isEmpty || arg.contains(" ") ? "\u{201C}\(arg)\u{201D}" : arg
        }).joined(separator: " ")
    }

    static func message(_ problem: RecipeProblem) -> String {
        switch problem {
        case .noName: L10n.tr("Give it a name.")
        case .programMissing: L10n.tr("Program not found. Use its full path.")
        case .programNotExecutable: L10n.tr("That file isn't a program that can run.")
        case .promptNotUsed: L10n.tr("Add {prompt} to the arguments, or send the question on standard input.")
        case .noTextField: L10n.tr("Name the field that holds the answer text.")
        }
    }
}

// MARK: - Test runs

/// Runs "Reply with OK" through the same runner the sidebar uses. One test per recipe at a time.
@MainActor @Observable
final class RecipeTester {
    enum Result: Equatable {
        case running
        case replied(String, ok: Bool)
        case failed(String)
    }

    var results: [String: Result] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func test(_ recipe: ToolRecipe) {
        tasks[recipe.id]?.cancel()
        results[recipe.id] = .running
        tasks[recipe.id] = Task { [weak self] in
            var reply = ""
            do {
                let provider = try ToolRecipeRunner.testProvider(recipe: recipe, model: "")
                for try await event in provider.stream(ToolRecipeRunner.testRequest) {
                    if case .text(let text) = event { reply += text }
                    if reply.count > 300 { break }
                }
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.results[recipe.id] = trimmed.isEmpty
                    ? .failed(L10n.tr("It ran but sent no answer. Check the output settings."))
                    : .replied("\u{201C}\(String(trimmed.prefix(80)))\u{201D}", ok: trimmed.localizedCaseInsensitiveContains("ok"))
            } catch is CancellationError {
                self?.results[recipe.id] = nil
            } catch let error as ReaderError {
                self?.results[recipe.id] = .failed(error.localizedMessage)
            } catch {
                self?.results[recipe.id] = .failed(error.localizedDescription)
            }
        }
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }
}
