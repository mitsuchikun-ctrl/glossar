import Foundation
import Testing
@testable import ReaderCore

// Fixtures: claude_code_stream.jsonl follows a real `claude -p --output-format stream-json --verbose
// --include-partial-messages` run (2.1.337, trimmed). The Codex and agy fixtures follow each tool's documented
// shape and are NOT recorded from live runs (no quota spent): treat those two as unverified.

struct FakeLauncher: SubprocessLauncher {
    var lines: [String] = []
    var failure: (any Error)?
    func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { c in
            lines.forEach { c.yield($0) }
            c.finish(throwing: failure)
        }
    }
}

private func lines(_ name: String) throws -> [String] {
    try fixture(name).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
}

private let subReq = ModelRequest(
    system: "RULES", turns: [ChatTurn(role: .user, text: "What is this?")], kind: .ask, question: "What is this?", quote: nil)
private let exe = URL(fileURLWithPath: "/bin/echo")
private let work = URL(fileURLWithPath: "/tmp/empty")

@Suite struct SubscriptionArgumentTests {
    @Test func claudeCodeFlags() throws {
        let spec = try SubscriptionTool.claudeCode.makeSpec(executable: exe, model: "claude-sonnet-5-5", request: subReq, workDirectory: work)
        let a = spec.arguments
        #expect(a.starts(with: ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages"]))
        #expect(a.contains("--no-session-persistence"))
        let tools = try #require(a.firstIndex(of: "--tools"))
        #expect(a[tools + 1] == "") // no tools at all
        #expect(a[try #require(a.firstIndex(of: "--model")) + 1] == "claude-sonnet-5-5")
        #expect(a[try #require(a.firstIndex(of: "--system-prompt")) + 1] == "RULES")
        #expect(!a.contains("--dangerously-skip-permissions"))
        #expect(spec.stdin == "What is this?")
        #expect(spec.removedEnvironment.contains("ANTHROPIC_API_KEY"))
        #expect(spec.workingDirectory == work)
    }

    @Test func codexFlags() throws {
        let spec = try SubscriptionTool.codex.makeSpec(executable: exe, model: "gpt-5.6-terra", request: subReq, workDirectory: work)
        let a = spec.arguments
        #expect(a.first == "exec")
        #expect(a[try #require(a.firstIndex(of: "-m")) + 1] == "gpt-5.6-terra")
        #expect(a[try #require(a.firstIndex(of: "-s")) + 1] == "read-only")
        #expect(a[try #require(a.firstIndex(of: "-C")) + 1] == work.path)
        #expect(a.contains("--skip-git-repo-check") && a.contains("--json") && a.last == "-")
        #expect(!a.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(spec.stdin?.contains("RULES") == true && spec.stdin?.contains("What is this?") == true)
    }

    @Test func geminiFlags() throws {
        let spec = try SubscriptionTool.gemini.makeSpec(executable: exe, model: "gemini-4-hydrogen-high", request: subReq, workDirectory: work)
        let a = spec.arguments
        #expect(a[try #require(a.firstIndex(of: "--model")) + 1] == "gemini-4-hydrogen-high")
        #expect(a[try #require(a.firstIndex(of: "--mode")) + 1] == "plan")
        #expect(a[try #require(a.firstIndex(of: "--output-format")) + 1] == "json")
        let p = try #require(a.firstIndex(of: "-p"))
        #expect(a[p + 1].contains("RULES") && a[p + 1].contains("What is this?"))
        #expect(!a.contains("--dangerously-skip-permissions"))
    }

    @Test func geminiRefusesHugePrompt() {
        var big = subReq
        big.turns = [ChatTurn(role: .user, text: String(repeating: "x", count: 250_000))]
        #expect(throws: ReaderError.contextTooLong) {
            try SubscriptionTool.gemini.makeSpec(executable: exe, model: "", request: big, workDirectory: work)
        }
    }

    @Test func emptyModelUsesDefault() throws {
        let spec = try SubscriptionTool.codex.makeSpec(executable: exe, model: "", request: subReq, workDirectory: work)
        #expect(spec.arguments.contains("gpt-5.6-terra"))
        #expect(SubscriptionTool.gemini.suggestedModels.first == "gemini-4-hydrogen-high")
    }

    @Test func promptIncludesDocumentAndHistory() {
        var r = subReq
        r.documentBlock = "DOC TEXT"
        r.turns = [ChatTurn(role: .user, text: "Q1"), ChatTurn(role: .assistant, text: "A1"), ChatTurn(role: .user, text: "Q2")]
        let text = SubscriptionTool.conversationText(r)
        #expect(text.hasPrefix("DOC TEXT"))
        #expect(text.contains("User: Q1") && text.contains("Assistant: A1"))
        #expect(text.hasSuffix("Q2"))
    }

    @Test func locatesByPathAndWellKnownFolders() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let found = SubscriptionTool.claudeCode.locate(home: home, path: "/x/bin", isExecutable: { $0 == "/Users/someone/.local/bin/claude" })
        #expect(found?.path == "/Users/someone/.local/bin/claude")
        let viaPath = SubscriptionTool.gemini.locate(home: home, path: "/x/bin:/y", isExecutable: { $0 == "/y/agy" })
        #expect(viaPath?.path == "/y/agy")
        #expect(SubscriptionTool.codex.locate(home: home, path: "", isExecutable: { _ in false }) == nil)
        #expect(SubscriptionTool.searchPath(existing: "/a:/usr/bin", home: home).hasPrefix("/a:/usr/bin:/Users/someone/.local/bin"))
    }

    @Test func providerCatalogHasSubscriptionGroup() {
        let kinds = ProviderCatalog.all.filter { $0.group == .subscription }.map(\.kind)
        #expect(kinds == [.claudeCode, .codexCLI, .geminiAgy, .customTool])
        #expect(ProviderKind.codexCLI.preset.needsAPIKey == false)
        #expect(ProviderKind.claudeCode.isSubscription && !ProviderKind.claudeCode.isLocal)
        #expect(ProviderKind.allCases.allSatisfy { SubscriptionTool(kind: $0).map { $0.kind == $0.kind } ?? true })
    }
}

@Suite struct SubscriptionParsingTests {
    @Test func claudeStreamTextAndThinking() async throws {
        let provider = SubscriptionProvider(tool: .claudeCode, model: "m", executable: exe,
                                            launcher: FakeLauncher(lines: try lines("claude_code_stream.jsonl")))
        let events = try await collectEvents(provider.stream(subReq))
        #expect(events == [.thinking("Plan the reply."), .text("Hel"), .text("lo.")]) // no duplicate from `assistant`
    }

    @Test func claudeFallsBackToAssistantMessageWithoutPartials() throws {
        var d = ClaudeCodeStreamDecoder(model: "m")
        #expect(try d.feed(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Whole."}]}}"#) == [.text("Whole.")])
        #expect(try d.feed(#"{"type":"result","is_error":false,"result":"Whole."}"#).isEmpty)
        var e = ClaudeCodeStreamDecoder(model: "m")
        #expect(try e.feed(#"{"type":"result","is_error":false,"result":"Only here."}"#) == [.text("Only here.")])
        #expect(try e.feed("not json").isEmpty)
    }

    @Test func claudeErrorsAreOneLine() async throws {
        for (file, expected) in [("claude_code_limit.jsonl", ReaderError.toolLimitReached(.claudeCode)),
                                 ("claude_code_not_logged_in.jsonl", .toolNotSignedIn(.claudeCode))] {
            let provider = SubscriptionProvider(tool: .claudeCode, model: "m", executable: exe,
                                                launcher: FakeLauncher(lines: try lines(file), failure: SubprocessFailure(exitCode: 1, stderr: "")))
            await #expect(throws: expected) { _ = try await collectEvents(provider.stream(subReq)) }
        }
    }

    @Test func codexEvents() async throws {
        let provider = SubscriptionProvider(tool: .codex, model: "m", executable: exe,
                                            launcher: FakeLauncher(lines: try lines("codex_events.jsonl")))
        let events = try await collectEvents(provider.stream(subReq))
        #expect(events == [.thinking("Thinking about it."), .text("First part."), .text("\n\nSecond part.")])
    }

    @Test func codexFailure() async throws {
        let provider = SubscriptionProvider(tool: .codex, model: "m", executable: exe,
                                            launcher: FakeLauncher(lines: try lines("codex_failed.jsonl")))
        await #expect(throws: ReaderError.toolLimitReached(.codexCLI)) { _ = try await collectEvents(provider.stream(subReq)) }
    }

    @Test func codexOlderMsgWrapper() throws {
        var d = CodexEventDecoder(model: "m")
        #expect(try d.feed(#"{"id":"0","msg":{"type":"agent_message","message":"Hi"}}"#) == [.text("Hi")])
    }

    @Test func agyJSONAndPlainText() async throws {
        let provider = SubscriptionProvider(tool: .gemini, model: "m", executable: exe,
                                            launcher: FakeLauncher(lines: try lines("agy_output.json")))
        #expect(try await collect(provider.stream(subReq)) == "The answer is 42.")
        #expect(try AgyOutputDecoder.decode("Just text.\nTwo lines.", model: "m") == [.text("Just text.\nTwo lines.")])
        #expect(try AgyOutputDecoder.decode(#"{"response":[{"role":"user","text":"q"},{"role":"model","text":"a"}]}"#, model: "m") == [.text("a")])
        #expect(throws: ReaderError.toolNotSignedIn(.geminiAgy)) {
            try AgyOutputDecoder.decode(#"{"error":{"message":"Not logged in. Please sign in."}}"#, model: "m")
        }
    }

    @Test func nonZeroExitUsesStderr() async throws {
        let provider = SubscriptionProvider(tool: .gemini, model: "m", executable: exe,
                                            launcher: FakeLauncher(failure: SubprocessFailure(exitCode: 1, stderr: "Quota exhausted for today")))
        await #expect(throws: ReaderError.toolLimitReached(.geminiAgy)) { _ = try await collectEvents(provider.stream(subReq)) }
        let silent = SubscriptionProvider(tool: .gemini, model: "m", executable: exe,
                                          launcher: FakeLauncher(failure: SubprocessFailure(exitCode: 7, stderr: "")))
        await #expect(throws: ReaderError.other("Gemini (Antigravity) stopped (exit 7).")) { _ = try await collectEvents(silent.stream(subReq)) }
    }

    @Test func missingToolIsNotInstalledError() throws {
        // Only meaningful where the tool really is absent; the mapping itself is what we check.
        #expect(ReaderError.toolNotInstalled(.claudeCode).message == "Claude Code isn't installed on this Mac.")
        #expect(ReaderError.toolNotInstalled(.customTool, name: "Grok").message == "Grok isn't on this Mac anymore.")
        #expect(ReaderError.toolNotInstalled(.customTool).message == "This AI app isn't on this Mac anymore.")
        #expect(ReaderError.toolNotSignedIn(.claudeCode).message == "Claude Code isn't signed in. Open Terminal and run `claude` once.")
    }
}

@Suite struct ProcessRunnerTests {
    @Test func runsAndStreamsLines() async throws {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], stdin: "a\nb\n",
                                  workingDirectory: FileManager.default.temporaryDirectory)
        var got: [String] = []
        for try await l in ProcessRunner().launch(spec) { got.append(l) }
        #expect(got == ["a", "b"])
    }

    @Test func nonZeroExitCarriesStderr() async {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo oops >&2; exit 3"],
                                  workingDirectory: FileManager.default.temporaryDirectory)
        await #expect(throws: SubprocessFailure(exitCode: 3, stderr: "oops\n")) {
            for try await _ in ProcessRunner().launch(spec) {}
        }
    }

    @Test func timeoutStopsTheProcess() async {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 0.3)
        await #expect(throws: ReaderError.timeout) { for try await _ in ProcessRunner().launch(spec) {} }
    }

    @Test func cancellingStopsTheProcess() async throws {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                  workingDirectory: FileManager.default.temporaryDirectory)
        let start = Date()
        let task = Task { for try await _ in ProcessRunner().launch(spec) {} }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = await task.result
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// A tool that exits without reading a large stdin: the write fails with EPIPE, never SIGPIPE (which would kill
    /// the test runner, like the app).
    @Test func toolThatIgnoresLargeStdinDoesNotCrash() async throws {
        let big = String(repeating: "x", count: 1_000_000)
        for _ in 0..<3 {
            let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], stdin: big,
                                      workingDirectory: FileManager.default.temporaryDirectory, timeout: 10)
            var got: [String] = []
            for try await l in ProcessRunner().launch(spec) { got.append(l) }
            #expect(got.isEmpty)
        }
    }

    /// The tool exits but leaves a background child holding stdout: the stream still ends soon after.
    @Test func backgroundChildHoldingStdoutDoesNotHang() async throws {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 30 & echo hi"],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 60)
        let start = Date()
        var got: [String] = []
        for try await l in ProcessRunner().launch(spec) { got.append(l) }
        #expect(got == ["hi"])
        #expect(Date().timeIntervalSince(start) < 6)
    }

    /// Timeout ends the whole process group, children included.
    @Test func timeoutEndsChildrenToo() async {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 30 & sleep 30"],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 0.3)
        let start = Date()
        await #expect(throws: ReaderError.timeout) { for try await _ in ProcessRunner().launch(spec) {} }
        #expect(Date().timeIntervalSince(start) < 6)
    }

    @Test func workingDirectoryAndEnvironment() async throws {
        let dir = FileManager.default.temporaryDirectory
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "pwd -P; echo ${HOME:+set}"],
                                  workingDirectory: dir)
        var got: [String] = []
        for try await l in ProcessRunner().launch(spec) { got.append(l) }
        #expect(got.count == 2 && got[0].hasSuffix(dir.standardizedFileURL.path) && got[1] == "set")
    }

    @Test func missingExecutable() async {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/nonexistent/tool"), arguments: [],
                                  workingDirectory: FileManager.default.temporaryDirectory)
        await #expect(throws: ReaderError.toolNotLaunchable("tool")) { for try await _ in ProcessRunner().launch(spec) {} }
    }
}
