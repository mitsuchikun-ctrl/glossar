import Foundation
import os

/// Runs the owner's own Claude Code / Codex / Gemini (Antigravity) CLI as a subprocess (IDEAS §5). The answer
/// markup, memory and quotes are handled downstream exactly as for an API provider. Stop or a new question
/// cancels the consuming task, which terminates the process.
public struct SubscriptionProvider: ModelProvider {
    public let tool: SubscriptionTool
    public var model: String
    let executable: URL
    let launcher: any SubprocessLauncher
    let timeout: TimeInterval

    public init(tool: SubscriptionTool, model: String, executable: URL,
                launcher: any SubprocessLauncher = ProcessRunner(),
                timeout: TimeInterval = SubscriptionTool.questionTimeout) {
        self.tool = tool
        self.model = model.isEmpty ? tool.suggestedModels[0] : model
        self.executable = executable
        self.launcher = launcher
        self.timeout = timeout
    }

    /// A new empty folder per question, so the tool has nothing of the user's to read.
    static func makeWorkDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIReader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Removes `AIReader-*` work folders older than `age` seconds (left behind by a crash or a force quit).
    /// Runs when a question starts, never at launch (C6).
    static func sweepStaleWorkDirectories(in directory: URL = FileManager.default.temporaryDirectory,
                                          olderThan age: TimeInterval = 3_600, now: Date = Date()) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return }
        for url in items where url.lastPathComponent.hasPrefix("AIReader-") {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true, let modified = values?.contentModificationDate,
                  now.timeIntervalSince(modified) > age else { continue }
            try? fm.removeItem(at: url)
        }
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let tool = self.tool, model = self.model, executable = self.executable, launcher = self.launcher, timeout = self.timeout
        return AsyncThrowingStream { continuation in
            let task = Task {
                var workDirectory: URL?
                defer { if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) } }
                do {
                    Self.sweepStaleWorkDirectories()
                    let dir = try Self.makeWorkDirectory()
                    workDirectory = dir
                    // A model the plan refused earlier in this launch: go straight to the next one (said once already).
                    var current = model
                    while RefusedModels.contains(tool, current), let next = tool.nextModel(after: current) { current = next }
                    var retried = false
                    var networkRetried = false
                    while true {
                        let spec = try tool.makeSpec(executable: executable, model: current, request: request,
                                                     workDirectory: dir, timeout: timeout)
                        var sawOutput = false
                        do {
                            try await Self.run(tool: tool, model: current, spec: spec, launcher: launcher,
                                               continuation: continuation, sawOutput: &sawOutput)
                            break
                        } catch ReaderError.modelNotLoaded(_, _) where !sawOutput && !retried {
                            // The plan refused this model: try the next one once, and say so once.
                            guard let next = tool.nextModel(after: current) else { throw ReaderError.modelNotLoaded(current, tool.kind) }
                            RefusedModels.insert(tool, current)
                            continuation.yield(.text(Self.modelSwitchNote(from: current, to: next)))
                            current = next
                            retried = true
                        } catch ReaderError.toolCouldntReachServer where !sawOutput && !networkRetried {
                            // A network drop (VPN, proxy): one more try by itself before showing anything.
                            networkRetried = true
                            try await Task.sleep(for: .seconds(1.5))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error is CancellationError ? error : (error as? ReaderError ?? error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(tool: SubscriptionTool, model: String, spec: SubprocessSpec, launcher: any SubprocessLauncher,
                            continuation: AsyncThrowingStream<StreamEvent, any Error>.Continuation,
                            sawOutput: inout Bool) async throws {
        var claude = ClaudeCodeStreamDecoder(model: model)
        var codex = CodexEventDecoder(model: model)
        var buffered: [String] = [] // agy: the whole document, decoded at the end
        var tail = "" // last lines, for error mapping when the process fails
        let name = tool.kind.displayName
        do {
            for try await line in launcher.launch(spec) {
                try Task.checkCancellation()
                switch tool {
                case .claudeCode: for e in try claude.feed(line) { sawOutput = true; continuation.yield(e) }
                case .codex: for e in try codex.feed(line) { sawOutput = true; continuation.yield(e) }
                case .gemini: buffered.append(line)
                }
                if tool != .claudeCode { tail = String((tail + "\n" + line).suffix(600)) }
            }
            if tool == .gemini {
                let output = buffered.joined(separator: "\n")
                try ToolFailure.checkAgyReply(output, appName: name)
                for e in try AgyOutputDecoder.decode(output, model: model) { sawOutput = true; continuation.yield(e) }
            }
        } catch let failure as SubprocessFailure {
            let text = [failure.stderr, tool == .codex ? codex.pendingError : "", tail].joined(separator: "\n")
            let mapped = SubscriptionErrors.map(text, kind: tool.kind, model: model)
            if case .other = mapped, ToolFailure.isNetworkDrop(text) { throw ReaderError.toolCouldntReachServer(name) }
            if case .other(let detail) = mapped, detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ReaderError.other("\(tool.kind.displayName) stopped (exit \(failure.exitCode)).")
            }
            throw ToolFailure.refine(mapped, appName: name)
        } catch let error as ReaderError {
            // Error JSON the tool printed itself (Claude Code result, Codex turn.failed, agy): never shown raw.
            throw ToolFailure.refine(error, appName: name)
        }
    }

    public func listModels() async throws -> [String] { tool.suggestedModels }

    /// One line before the answer when the plan refused the chosen model.
    static func modelSwitchNote(from old: String, to new: String) -> String {
        switch AppLanguage.current {
        case .chinese: "*你的套餐不含 \(old)，这次改用 \(new)。*\n\n"
        case .english: "*\(old) isn't on your plan, so this answer uses \(new).*\n\n"
        }
    }
}

/// Models a plan refused during this launch, so later questions skip them without a new note.
enum RefusedModels {
    private static let lock = OSAllocatedUnfairLock(initialState: Set<String>())

    static func contains(_ tool: SubscriptionTool, _ model: String) -> Bool {
        lock.withLock { $0.contains("\(tool.recipeID)/\(model)") }
    }

    static func insert(_ tool: SubscriptionTool, _ model: String) {
        _ = lock.withLock { $0.insert("\(tool.recipeID)/\(model)") }
    }

    /// Tests only.
    static func reset() { lock.withLock { $0.removeAll() } }
}
