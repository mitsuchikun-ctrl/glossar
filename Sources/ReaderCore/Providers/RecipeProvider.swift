import Foundation

// Runs a user-added `ToolRecipe` (IDEAS §5 "AI Bot").

/// Turns a recipe into one command. Pure data, so tests can check it. Never a shell: the program gets an
/// argument array, and `{prompt}` / `{model}` are filled in inside single arguments (never split, never escaped).
public enum RecipeCommand {
    /// The arguments with `{model}` and `{prompt}` filled in. An argument that is exactly `{model}` is dropped
    /// when there is no model (together with the flag right before it in the template, e.g. `--model {model}`), so
    /// the tool picks. Only that paired flag goes, never an earlier unrelated argument.
    /// Text inside the prompt is never scanned again, so a `{model}` in a document stays as it is.
    /// `{folder}` is the empty work folder of this run (for tools that take a working folder as an argument).
    public static func arguments(_ template: [String], model: String, prompt: String?, folder: String = "") -> [String] {
        var out: [String] = []
        for (index, arg) in template.enumerated() {
            if model.isEmpty {
                if arg == "{model}" { continue }
                // The flag paired with a following `{model}` (e.g. `--model`, `-m`).
                if arg.hasPrefix("-"), index + 1 < template.count, template[index + 1] == "{model}" { continue }
            }
            let pieces = arg.components(separatedBy: "{prompt}")
                .map { $0.replacingOccurrences(of: "{model}", with: model).replacingOccurrences(of: "{folder}", with: folder) }
            out.append(pieces.joined(separator: prompt ?? ""))
        }
        return out
    }

    /// The command for one question. `prompt` goes in as one argument or on stdin, as the recipe says.
    public static func makeSpec(recipe: ToolRecipe, model: String, prompt: String, workDirectory: URL,
                                timeout: TimeInterval = SubscriptionTool.questionTimeout) throws -> SubprocessSpec {
        let model = model.isEmpty ? (recipe.models.first ?? "") : model
        switch recipe.input {
        case .argument:
            guard prompt.utf8.count <= SubscriptionTool.maxArgumentBytes else { throw ReaderError.contextTooLong }
            return SubprocessSpec(executable: URL(fileURLWithPath: recipe.program),
                                  arguments: arguments(recipe.arguments, model: model, prompt: prompt, folder: workDirectory.path),
                                  stdin: nil, workingDirectory: workDirectory, timeout: timeout)
        case .stdin:
            return SubprocessSpec(executable: URL(fileURLWithPath: recipe.program),
                                  arguments: arguments(recipe.arguments, model: model, prompt: "", folder: workDirectory.path),
                                  stdin: prompt, workingDirectory: workDirectory, timeout: timeout)
        }
    }
}

/// `textField` lookup in one JSON line: a dotted path such as `delta.text` or `choices.0.delta.content`.
public enum JSONLineField {
    public static func extract(_ line: String, path: String) -> String? {
        guard let data = line.data(using: .utf8),
              var value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        for key in path.split(separator: ".").map(String.init) where !key.isEmpty {
            if let dict = value as? [String: Any], let next = dict[key] {
                value = next
            } else if let array = value as? [Any], let index = Int(key), array.indices.contains(index) {
                value = array[index]
            } else {
                return nil
            }
        }
        return value as? String
    }
}

/// What is wrong with a recipe before it may run. Empty = fine.
public enum RecipeProblem: Sendable, Hashable {
    case noName
    case programMissing
    case programNotExecutable
    /// `.argument` input but no `{prompt}` in the arguments: the tool would never see the question.
    case promptNotUsed
    /// `.jsonl` output without a field name.
    case noTextField
}

public enum RecipeValidation {
    public static func problems(_ recipe: ToolRecipe,
                                fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> [RecipeProblem] {
        var out: [RecipeProblem] = []
        if recipe.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.noName) }
        if !recipe.program.hasPrefix("/") || !fileExists(recipe.program) {
            out.append(.programMissing)
        } else if !isExecutable(recipe.program) {
            out.append(.programNotExecutable)
        }
        if recipe.input == .argument && !recipe.arguments.contains(where: { $0.contains("{prompt}") }) {
            out.append(.promptNotUsed)
        }
        if recipe.output == .jsonl && (recipe.textField ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            out.append(.noTextField)
        }
        return out
    }

    /// A file-name-safe id from a name: lower-case letters, digits and dashes.
    public static func makeID(from name: String) -> String {
        let mapped = name.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        let id = String(mapped).split(separator: "-").joined(separator: "-")
        return id.isEmpty ? "tool" : id
    }
}

/// A custom command-line AI tool. Same safety as the built-ins: an empty work folder per question, no shell,
/// a time limit, and Stop (cancelling the consumer) terminates the process.
public struct RecipeProvider: ModelProvider {
    public let recipe: ToolRecipe
    public var model: String
    let launcher: any SubprocessLauncher
    let timeout: TimeInterval

    public init(recipe: ToolRecipe, model: String, launcher: any SubprocessLauncher = ProcessRunner(),
                timeout: TimeInterval = SubscriptionTool.questionTimeout) {
        self.recipe = recipe
        self.model = model
        self.launcher = launcher
        self.timeout = timeout
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let recipe = self.recipe, model = self.model, launcher = self.launcher, timeout = self.timeout
        return AsyncThrowingStream { continuation in
            let task = Task {
                var workDirectory: URL?
                defer { if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) } }
                do {
                    SubscriptionProvider.sweepStaleWorkDirectories()
                    let dir = try SubscriptionProvider.makeWorkDirectory()
                    workDirectory = dir
                    let spec = try RecipeCommand.makeSpec(recipe: recipe, model: model, prompt: SubscriptionTool.fullPrompt(request),
                                                          workDirectory: dir, timeout: timeout)
                    // A network drop (VPN, proxy) is tried once more by itself before anything is shown.
                    var attempt = 0
                    while true {
                        var sawLine = false
                        do {
                            for try await line in launcher.launch(spec) {
                                try Task.checkCancellation()
                                switch recipe.output {
                                case .text:
                                    continuation.yield(.text(sawLine ? "\n" + line : line))
                                    sawLine = true
                                case .jsonl:
                                    if let text = JSONLineField.extract(line, path: recipe.textField ?? ""), !text.isEmpty {
                                        sawLine = true
                                        continuation.yield(.text(text))
                                    }
                                }
                            }
                            break
                        } catch let failure as SubprocessFailure {
                            if !sawLine, attempt == 0, ToolFailure.isNetworkDrop(failure.stderr) {
                                attempt += 1
                                try await Task.sleep(for: .seconds(1.5))
                                continue
                            }
                            throw Self.error(for: failure, name: recipe.name)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] { recipe.models }

    /// A failed run in plain words: a dropped connection says so; otherwise the tool's first lines (never raw JSON
    /// beyond a short cut).
    static func error(for failure: SubprocessFailure, name: String) -> ReaderError {
        if ToolFailure.isNetworkDrop(failure.stderr) { return .toolCouldntReachServer(name) }
        let detail = failure.stderr.split(separator: "\n").first.map(String.init) ?? ""
        return .other(detail.isEmpty ? "\(name) stopped (exit \(failure.exitCode))." : "\(name): \(detail)")
    }
}
