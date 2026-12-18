import Foundation
import Testing
@testable import ReaderCore

// System proxy → environment, network-drop classification and retry, agy answers (not plans),
// catalog-driven Set Up, sign-in output (QR), Node.js helpers, Doubao Connect with a fake Mac.

private var proxyMac: [String: Any] { [
    "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7897,
    "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7897,
    "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7898,
    "ExceptionsList": ["127.0.0.1", "192.168.0.0/16", "localhost", "*.local", "<local>", "*.crashlytics.com"],
] }

@Suite struct SystemProxyTests {
    @Test func readsSystemDictionary() {
        let p = SystemProxy(dictionary: proxyMac)
        #expect(p.https == .init(host: "127.0.0.1", port: 7897))
        #expect(p.socks == .init(host: "127.0.0.1", port: 7898))
        #expect(p.exceptions.count == 6)
    }

    @Test func disabledOrBadEntriesAreIgnored() {
        let p = SystemProxy(dictionary: ["HTTPSEnable": 0, "HTTPSProxy": "x", "HTTPSPort": 1,
                                         "HTTPEnable": 1, "HTTPProxy": "", "HTTPPort": 80,
                                         "SOCKSEnable": 1, "SOCKSProxy": "s", "SOCKSPort": 0])
        #expect(p.isEmpty)
        #expect(p.environment(existing: [:]).isEmpty)
    }

    @Test func mapsToVariablesBothCases() {
        let env = SystemProxy(dictionary: proxyMac).environment(existing: [:])
        #expect(env["HTTPS_PROXY"] == "http://127.0.0.1:7897" && env["https_proxy"] == "http://127.0.0.1:7897")
        #expect(env["HTTP_PROXY"] == "http://127.0.0.1:7897" && env["http_proxy"] == "http://127.0.0.1:7897")
        #expect(env["ALL_PROXY"] == "socks5://127.0.0.1:7898" && env["all_proxy"] == "socks5://127.0.0.1:7898")
    }

    @Test func exceptionsBecomeNoProxy() {
        let no = SystemProxy(dictionary: proxyMac).environment(existing: [:])["NO_PROXY"] ?? ""
        let items = no.split(separator: ",").map(String.init)
        #expect(items.starts(with: ["localhost", "127.0.0.1", "::1"]))
        #expect(items.contains(".local") && items.contains(".crashlytics.com") && items.contains("192.168.0.0/16"))
        #expect(!items.contains("<local>") && !items.contains("*.local"))
    }

    @Test func existingVariablesWin() {
        let env = SystemProxy(dictionary: proxyMac).environment(existing: ["https_proxy": "http://mine:1", "NO_PROXY": "x"])
        #expect(env["HTTPS_PROXY"] == nil && env["https_proxy"] == nil)
        #expect(env["HTTP_PROXY"] != nil)
        #expect(env["NO_PROXY"] == nil)
    }

    @Test func httpOnlyProxyFillsHTTPS() {
        let p = SystemProxy(http: .init(host: "h", port: 8080))
        let env = p.environment(existing: [:])
        #expect(env["HTTPS_PROXY"] == "http://h:8080" && env["ALL_PROXY"] == "http://h:8080")
    }

    @Test func childEnvironmentAddsProxyAndKeepsSpecWins() {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [],
                                  workingDirectory: URL(fileURLWithPath: "/tmp"),
                                  removedEnvironment: ["SECRET"], environment: ["PATH": "/node/bin"])
        let env = ProcessBox.childEnvironment(spec: spec, inherited: ["SECRET": "1", "HOME": "/h"],
                                              proxy: SystemProxy(dictionary: proxyMac))
        #expect(env["SECRET"] == nil && env["HOME"] == "/h")
        #expect(env["HTTPS_PROXY"] == "http://127.0.0.1:7897")
        #expect(env["PATH"] == "/node/bin")
    }

    @Test func noProxyMeansNothingAdded() {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [], workingDirectory: URL(fileURLWithPath: "/tmp"))
        let env = ProcessBox.childEnvironment(spec: spec, inherited: [:], proxy: SystemProxy())
        #expect(env.keys.sorted() == ["PATH"])
    }
}

@Suite struct ToolFailureTests {
    @Test func classifiesDrops() {
        #expect(ToolFailure.isNetworkDrop(#"Eligibility check failed: Post "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist": EOF"#))
        #expect(ToolFailure.isNetworkDrop("read tcp 10.0.0.2:5->1.2.3.4:443: connection reset by peer"))
        #expect(ToolFailure.isNetworkDrop("dial tcp: i/o timeout"))
        #expect(ToolFailure.isNetworkDrop("fetch failed: ECONNRESET"))
        #expect(!ToolFailure.isNetworkDrop("Not logged in. Please run /login"))
        #expect(!ToolFailure.isNetworkDrop("Something thereof happened"))
    }

    @Test func signInWords() {
        #expect(ToolFailure.looksLikeSignInNeeded("Error: Not logged in"))
        #expect(ToolFailure.looksLikeSignInNeeded("HTTP 401 Unauthorized"))
        #expect(!ToolFailure.looksLikeSignInNeeded("EOF"))
    }

    @Test func refineTurnsRawDropIntoPlainError() {
        #expect(ToolFailure.refine(.other("{\"error\":\"EOF\"}"), appName: "Gemini") == .toolCouldntReachServer("Gemini"))
        #expect(ToolFailure.refine(.other("odd"), appName: "Gemini") == .other("odd"))
        #expect(ReaderError.toolCouldntReachServer("Gemini").message
                == "Gemini couldn't reach its server. Check your VPN or internet, then click Try Again.")
    }

    @Test func agyPlanReplyAndFailedStatus() {
        let plan = #"{"status":"SUCCESS","response":"I have created the implementation plan in [implementation_plan.md](file:///x). Please review and approve it to proceed.\n"}"#
        #expect(throws: ReaderError.emptyAnswer) { try ToolFailure.checkAgyReply(plan, appName: "Gemini") }
        let ok = #"{"status":"SUCCESS","response":"OK\n"}"#
        #expect(throws: Never.self) { try ToolFailure.checkAgyReply(ok, appName: "Gemini") }
        let eof = #"{"status":"ERROR","error":"Eligibility check failed: Post https://x: EOF"}"#
        #expect(throws: ReaderError.toolCouldntReachServer("Gemini")) { try ToolFailure.checkAgyReply(eof, appName: "Gemini") }
    }

    @Test func geminiPromptSaysAnswerInChat() throws {
        let req = ModelRequest(system: "RULES", turns: [ChatTurn(role: .user, text: "Hi")], kind: .ask, question: "Hi", quote: nil)
        let spec = try SubscriptionTool.gemini.makeSpec(executable: URL(fileURLWithPath: "/bin/echo"), model: "m", request: req,
                                                        workDirectory: URL(fileURLWithPath: "/tmp/e"))
        #expect(spec.arguments.last?.hasPrefix(SubscriptionTool.geminiAnswerRule) == true)
        #expect(spec.arguments.contains("plan") && !spec.arguments.contains("--dangerously-skip-permissions"))
    }
}

/// Fails with the given errors first, then answers.
private final class FlakyLauncher: SubprocessLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [SubprocessFailure]
    private(set) var launches = 0
    let lines: [String]
    init(failures: [SubprocessFailure], lines: [String]) { self.failures = failures; self.lines = lines }
    func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error> {
        let failure: SubprocessFailure? = lock.withLock { launches += 1; return failures.isEmpty ? nil : failures.removeFirst() }
        return AsyncThrowingStream { c in
            if let failure { c.finish(throwing: failure) } else { lines.forEach { c.yield($0) }; c.finish() }
        }
    }
    var count: Int { lock.withLock { launches } }
}

private let dropFailure = SubprocessFailure(exitCode: 1, stderr: "Eligibility check failed: Post https://x: EOF")
private let req = ModelRequest(system: "R", turns: [ChatTurn(role: .user, text: "Hi")], kind: .ask, question: "Hi", quote: nil)

private func collect(_ provider: some ModelProvider) async throws -> String {
    var out = ""
    for try await e in provider.stream(req) { if case .text(let t) = e { out += t } }
    return out
}

@Suite struct NetworkRetryTests {
    @Test func geminiRetriesOnceAfterDrop() async throws {
        let l = FlakyLauncher(failures: [dropFailure], lines: [#"{"status":"SUCCESS","response":"OK"}"#])
        let p = SubscriptionProvider(tool: .gemini, model: "m", executable: URL(fileURLWithPath: "/bin/echo"), launcher: l)
        #expect(try await collect(p) == "OK")
        #expect(l.count == 2)
    }

    @Test func geminiShowsPlainMessageAfterSecondDrop() async {
        let l = FlakyLauncher(failures: [dropFailure, dropFailure], lines: [])
        let p = SubscriptionProvider(tool: .gemini, model: "m", executable: URL(fileURLWithPath: "/bin/echo"), launcher: l)
        await #expect(throws: ReaderError.toolCouldntReachServer("Gemini (Antigravity)")) { _ = try await collect(p) }
        #expect(l.count == 2)
    }

    @Test func recipeRetriesAndNamesTheApp() async throws {
        let recipe = ToolRecipe(id: "x", name: "Qwen", program: "/bin/echo", arguments: ["-p", "{prompt}"], enabled: true)
        let l = FlakyLauncher(failures: [SubprocessFailure(exitCode: 1, stderr: "read: connection reset by peer")], lines: ["OK"])
        #expect(try await collect(RecipeProvider(recipe: recipe, model: "", launcher: l)) == "OK")
        let l2 = FlakyLauncher(failures: [dropFailure, dropFailure], lines: [])
        await #expect(throws: ReaderError.toolCouldntReachServer("Qwen")) { _ = try await collect(RecipeProvider(recipe: recipe, model: "", launcher: l2)) }
    }

    @Test func folderPlaceholderIsFilled() {
        let args = RecipeCommand.arguments(AIAppSetUp.arguments(for: AIAppCatalog.entry(id: "doubao-cli")!), model: "", prompt: "hi", folder: "/tmp/w")
        #expect(args == ["-C", "/tmp/w", "--permission-mode", "ask_always", "-p", "hi"])
    }
}

private final class Mac: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    var executables: Set<String>
    var opened: [URL] = []
    var commands: [SubprocessSpec] = []
    var onRun: @Sendable (Mac, SubprocessSpec) -> CommandResult = { _, _ in CommandResult(exitCode: 0) }
    init(executables: Set<String> = []) { self.executables = executables }
    func run(_ spec: SubprocessSpec) async throws -> CommandResult {
        lock.withLock { commands.append(spec) }
        return onRun(self, spec)
    }
    func openInBrowser(_ url: URL) async throws { lock.withLock { opened.append(url) } }
    func isExecutable(_ path: String) -> Bool { lock.withLock { executables.contains(path) } }
    func fileExists(_ path: String) -> Bool { false }
    func add(_ p: String) { lock.withLock { _ = executables.insert(p) } }
}

private let home = URL(fileURLWithPath: "/Users/tester")

@Suite struct AIAppSetUpTests {
    @Test func routesByCatalog() {
        if case .cli(let e) = AIAppSetUp.route(for: " Qwen ") { #expect(e.id == "qwen") } else { Issue.record("qwen") }
        if case .apiOnly(let e) = AIAppSetUp.route(for: "DeepSeek") { #expect(e.apiBaseURL?.host == "api.deepseek.com") } else { Issue.record("deepseek") }
        if case .unknown(let n) = AIAppSetUp.route(for: "Frobnicator") { #expect(n == "Frobnicator") } else { Issue.record("unknown") }
        if case .cli(let e) = AIAppSetUp.route(for: "元宝") { #expect(e.id == "codebuddy") } else { Issue.record("yuanbao") }
    }

    @Test func guideURLs() {
        #expect(AIAppSetUp.guideURL(for: AIAppSetUp.route(for: "Kimi"))?.host == "www.kimi.com")
        let search = AIAppSetUp.guideURL(for: .unknown("Frob Nicator"))
        #expect(search?.host == "www.google.com")
        #expect(search?.absoluteString.contains("Frob%20Nicator%20official%20CLI%20install") == true
                || search?.absoluteString.contains("Frob+Nicator") == true)
        #expect(AIAppSetUp.guideURL(for: AIAppSetUp.route(for: "DeepSeek")) == nil)
    }

    @Test func doubaoNeverGetsAlwaysAllow() {
        let args = AIAppSetUp.arguments(for: AIAppCatalog.entry(id: "doubao-cli")!)
        #expect(args.contains("ask_always") && args.contains("-C"))
        #expect(!args.joined().contains("always_allow") && !args.joined().contains("dangerously"))
        #expect(AIAppSetUp.arguments(for: AIAppCatalog.entry(id: "qwen")!) == ["-p", "{prompt}"])
    }

    @Test func notInstalled() async {
        let out = await AIAppSetUp.run(entry: AIAppCatalog.entry(id: "qwen")!, runner: Mac(), home: home, path: "/x",
                                       progress: { _ in }, test: { _ in .answered })
        #expect(out == .notInstalled)
    }

    @Test func worksWithoutSignIn() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/qwen"])
        let out = await AIAppSetUp.run(entry: AIAppCatalog.entry(id: "qwen")!, runner: mac, home: home, path: "/x",
                                       progress: { _ in }, test: { _ in .answered })
        guard case .works(let r) = out else { Issue.record("not works"); return }
        #expect(r.program == "/opt/homebrew/bin/qwen" && r.id == "qwen" && r.arguments == ["-p", "{prompt}"])
        #expect(mac.commands.isEmpty)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func next() -> Int { lock.withLock { n += 1; return n } }
    }

    @Test func signsInThenWorks() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/kimi"])
        mac.onRun = { _, _ in CommandResult(exitCode: 0) }
        let calls = Calls()
        let steps = StepLog()
        let out = await AIAppSetUp.run(entry: AIAppCatalog.entry(id: "kimi")!, runner: mac, home: home, path: "/x",
                                       progress: { steps.add($0) },
                                       test: { _ in calls.next() == 1 ? .failed(.other("Not logged in")) : .answered })
        guard case .works = out else { Issue.record("not works"); return }
        #expect(mac.commands.count == 1)
        #expect(mac.commands[0].executable.path == "/opt/homebrew/bin/kimi" && mac.commands[0].arguments == ["login"])
        #expect(steps.all.contains(.signingIn(code: nil)))
    }

    @Test func dropIsNotASignInProblem() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/kimi"])
        let out = await AIAppSetUp.run(entry: AIAppCatalog.entry(id: "kimi")!, runner: mac, home: home, path: "/x",
                                       progress: { _ in }, test: { _ in .failed(.toolCouldntReachServer("Kimi")) })
        #expect(out == .noWay(.toolCouldntReachServer("Kimi")))
        #expect(mac.commands.isEmpty)
    }

    @Test func qrSignInShowsCodeAndOpensAddress() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/doubao"])
        let qr = (0..<9).map { _ in "██  ██▄▄██  ██▀▀██" }.joined(separator: "\n")
        mac.onRun = { _, _ in CommandResult(exitCode: 0, stdout: "Open https://example.com/qr?x=1\n" + qr + "\nWaiting…\n") }
        let codes = StepLog()
        let ok = await AIAppSignIn.start(entry: AIAppCatalog.entry(id: "doubao-cli")!, program: "/opt/homebrew/bin/doubao",
                                         runner: mac, timeout: 5) { codes.add(.signingIn(code: $0)) }
        #expect(ok)
        #expect(codes.all.contains { if case .signingIn(let c?) = $0 { return c.split(separator: "\n").count == 9 } else { return false } })
        #expect(mac.commands[0].arguments == ["login"])
    }

    @Test func terminalQRHelpers() {
        #expect(TerminalQR.block(from: ["hello", "world"]) == nil)
        #expect(TerminalQR.webAddress(in: "go to https://a.example/x?y=1 now")?.host == "a.example")
        #expect(TerminalQR.webAddress(in: "http://localhost:1/cb https://127.0.0.1/x") == nil)
    }

    @Test func nodeHelpers() {
        #expect(NodeLocator.majorVersion("v22.11.0\n") == 22)
        #expect(NodeLocator.majorVersion("garbage") == nil)
        let index = #"[{"version":"v25.1.0","lts":false},{"version":"v24.11.1","lts":"Krypton"},{"version":"v22.1.0","lts":"Jod"}]"#
        #expect(NodeLocator.latestLTS(indexJSON: index) == "v24.11.1")
        #expect(NodeLocator.pkgURL(version: "v24.11.1")?.absoluteString == "https://nodejs.org/dist/v24.11.1/node-v24.11.1.pkg")
        #expect(NodeLocator.pkgURL(version: "v1; rm") == nil)
        let found = NodeLocator.find(home: home, isExecutable: { $0 == "/Users/tester/.nvm/versions/node/v22.1.0/bin/node" },
                                     list: { _ in ["v20.0.0", "v22.1.0", "x"] })
        #expect(found == "/Users/tester/.nvm/versions/node/v22.1.0/bin/node")
        #expect(NodeLocator.isOfficialSignature("Status: signed by a certificate trusted by macOS\n   1. Developer ID Installer: OpenJS Foundation (HX7739G8FX)"))
        #expect(!NodeLocator.isOfficialSignature("Status: no signature"))
        #expect(!NodeLocator.isOfficialSignature("Status: signed by a certificate trusted by macOS\n 1. Developer ID Installer: Someone Else (ABC)"))
    }
}

private final class StepLog: @unchecked Sendable {
    private let lock = NSLock(); private var items: [AIAppSetUp.Progress] = []
    func add(_ p: AIAppSetUp.Progress) { lock.withLock { items.append(p) } }
    var all: [AIAppSetUp.Progress] { lock.withLock { items } }
}

@Suite struct DoubaoConnectTests {
    private func connector(_ mac: Mac) -> PlanConnector {
        var timing = PlanConnector.Timing()
        timing.installTimeout = 4; timing.loginTimeout = 4; timing.pollInterval = 1
        return PlanConnector(runner: mac, home: home, timing: timing, freeDiskGB: { 100 }, sleep: { _ in }, searchPath: "")
    }

    private func steps(_ c: PlanConnector) async -> [ConnectStep] {
        var out: [ConnectStep] = []
        for await p in c.connect(.doubao) { out.append(p.step) }
        return out
    }

    @Test func descriptionAsksForPassword() {
        let d = PlanConnectDescription.make(for: .doubao)
        #expect(d.mayAskForMacPassword && d.install == .npmPackage(name: "@bytedance/doubao-cli"))
        #expect(d.login == .toolCommand(arguments: ["login"]))
    }

    @Test func installedAndSignedInGoesStraightToTest() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/doubao"])
        mac.onRun = { _, spec in
            spec.arguments.first == "auth" ? CommandResult(exitCode: 0) : CommandResult(exitCode: 0, stdout: "OK\n")
        }
        let s = await steps(connector(mac))
        #expect(s == [.checking, .testing, .ready(recipeID: "doubao-cli")])
        let ask = mac.commands.last!
        #expect(ask.arguments.contains("ask_always") && ask.arguments.contains("-C"))
        #expect(!ask.arguments.joined().contains("always_allow"))
        #expect(mac.commands[0].arguments == ["auth", "status", "--verify"])
    }

    @Test func installsPackageWithNodePresentThenSignsIn() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/node", "/opt/homebrew/bin/npm"])
        let signedIn = Flag()
        mac.onRun = { mac, spec in
            let a = spec.arguments
            if spec.executable.lastPathComponent == "node" { return CommandResult(exitCode: 0, stdout: "v22.1.0\n") }
            if spec.executable.lastPathComponent == "npm" { mac.add("/Users/tester/.npm-global/bin/doubao"); return CommandResult(exitCode: 0) }
            if a.first == "auth" { return signedIn.value ? CommandResult(exitCode: 0) : CommandResult(exitCode: 1) }
            if a == ["login"] { signedIn.set(); return CommandResult(exitCode: 0, stdout: "scan\n") }
            return CommandResult(exitCode: 0, stdout: "OK")
        }
        let s = await steps(connector(mac))
        #expect(s.last == .ready(recipeID: "doubao-cli"))
        let npm = mac.commands.first { $0.executable.lastPathComponent == "npm" }
        #expect(npm?.arguments.starts(with: ["install", "-g", "@bytedance/doubao-cli"]) == true)
        #expect(npm?.arguments.contains("--registry=https://registry.npmjs.org/") == true)
        #expect(npm?.environment["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true)
        #expect(s.contains(.waitingForLogin))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.withLock { v = true } }
        var value: Bool { lock.withLock { v } }
    }

    @Test func loginNotFinishedFails() async {
        let mac = Mac(executables: ["/opt/homebrew/bin/doubao"])
        mac.onRun = { _, spec in CommandResult(exitCode: spec.arguments.first == "auth" || spec.arguments == ["login"] ? 1 : 0) }
        let s = await steps(connector(mac))
        #expect(s.last == .failed(.loginNotFinished))
    }
}
