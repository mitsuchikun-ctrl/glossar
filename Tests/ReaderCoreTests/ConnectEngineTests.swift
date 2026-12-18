import Foundation
import Testing
@testable import ReaderCore

/// Fake Mac: records every command, answers from a script, installs nothing. The lock makes the recorded state
/// safe to share between the engine's task and the test (`@unchecked Sendable`: all state is behind `lock`).
private final class FakeRunner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [SubprocessSpec] = []
    private var _opened: [URL] = []
    private var _files: Set<String>
    private var _executables: Set<String>
    /// Called for every `run`; may change the fake Mac (e.g. "installing" adds the executable).
    var onRun: @Sendable (FakeRunner, SubprocessSpec) throws -> CommandResult = { _, _ in CommandResult(exitCode: 0) }

    init(files: Set<String> = [], executables: Set<String> = []) {
        _files = files
        _executables = executables
    }

    var commands: [SubprocessSpec] { lock.withLock { _commands } }
    var opened: [URL] { lock.withLock { _opened } }
    func addFile(_ p: String) { lock.withLock { _ = _files.insert(p) } }
    func addExecutable(_ p: String) { lock.withLock { _ = _executables.insert(p) } }

    func run(_ spec: SubprocessSpec) async throws -> CommandResult {
        lock.withLock { _commands.append(spec) }
        return try onRun(self, spec)
    }
    func openInBrowser(_ url: URL) async throws { lock.withLock { _opened.append(url) } }
    func isExecutable(_ path: String) -> Bool { lock.withLock { _executables.contains(path) } }
    func fileExists(_ path: String) -> Bool { lock.withLock { _files.contains(path) } }
}

private let home = URL(fileURLWithPath: "/Users/tester")

private func connector(_ runner: FakeRunner, disk: Int = 100, loginTimeout: TimeInterval = 4) -> PlanConnector {
    var timing = PlanConnector.Timing()
    timing.loginTimeout = loginTimeout
    timing.installTimeout = 4
    timing.pollInterval = 1
    return PlanConnector(runner: runner, home: home, timing: timing, freeDiskGB: { disk },
                         sleep: { _ in }, searchPath: "")
}

private func events(_ c: PlanConnector, _ plan: AIPlan, stop: ConnectStopToken = ConnectStopToken()) async -> [ConnectProgress] {
    var out: [ConnectProgress] = []
    for await p in c.connect(plan, stop: stop) { #expect(p.plan == plan); out.append(p) }
    return out
}

/// Ordinary step events only (milestone events are checked in their own tests).
private func steps(_ c: PlanConnector, _ plan: AIPlan) async -> [ConnectStep] {
    await events(c, plan).filter { $0.milestone == nil }.map(\.step)
}

private let claudePath = "/Users/tester/.local/bin/claude"
private let okAnswer = CommandResult(exitCode: 0, stdout: "{\"text\":\"OK\"}\n")

@Suite struct ConnectEngineTests {
    // MARK: Descriptions

    @Test func handCheckedPlansHaveOfficialMethods() {
        for plan in AIPlan.allCases where plan != .grok {
            let d = PlanConnectDescription.make(for: plan)
            #expect(d.tool == plan.tool)
            #expect(d.testPrompt == "Reply with OK")
            switch d.install {
            case .officialScript(let url), .macApp(_, let url): #expect(url.scheme == "https")
            case .npmPackage(let name): #expect(plan == .doubao && name == "@bytedance/doubao-cli")
            default: Issue.record("no official install")
            }
        }
        let claude = PlanConnectDescription.make(for: .claude)
        #expect(claude.install == .officialScript(url: URL(string: "https://claude.ai/install.sh")!))
        #expect(claude.login == .toolCommand(arguments: ["auth", "login"]))
        #expect(PlanConnectDescription.make(for: .chatGPT).login == .toolCommand(arguments: ["login"]))
        #expect(PlanConnectDescription.make(for: .gemini).login == .insideApp(appName: "Gemini"))
    }

    @Test func grokIsNotSupported() async {
        let d = PlanConnectDescription.make(for: .grok)
        #expect(d.install == .notAvailable && d.login == .notAvailable && d.tool == nil)
        let s = await steps(connector(FakeRunner()), .grok)
        #expect(s == [.checking, .failed(.planNotSupported)])
    }

    // MARK: Flow

    @Test func alreadyInstalledAndSignedInSkipsToTest() async {
        let r = FakeRunner(files: ["/Users/tester/.claude/.credentials.json"], executables: [claudePath])
        r.onRun = { _, _ in okAnswer }
        let s = await steps(connector(r), .claude)
        #expect(s == [.checking, .testing, .ready(recipeID: "claudeCode")])
        #expect(r.commands.count == 1)
        #expect(r.commands[0].executable.path == claudePath)
        #expect(r.commands[0].stdin?.contains("Reply with OK") == true)
        #expect(r.opened.isEmpty)
    }

    @Test func installsLogsInThenTests() async {
        let r = FakeRunner()
        r.onRun = { fake, spec in
            if spec.executable.path == "/bin/bash" {
                #expect(spec.arguments.last?.contains("https://claude.ai/install.sh") == true)
                fake.addExecutable(claudePath)
                return CommandResult(exitCode: 0)
            }
            if spec.arguments == ["auth", "login"] {
                fake.addFile("/Users/tester/.claude/.credentials.json")
                return CommandResult(exitCode: 0)
            }
            return okAnswer
        }
        let s = await steps(connector(r), .claude)
        #expect(s == [.checking, .installing(fraction: nil), .waitingForLogin, .testing, .ready(recipeID: "claudeCode")])
    }

    @Test func installLineIsFixedAndNeverCarriesUserText() async {
        let r = FakeRunner()
        r.onRun = { _, _ in CommandResult(exitCode: 1, stderr: "boom") }
        _ = await steps(connector(r), .chatGPT)
        let spec = r.commands[0]
        #expect(spec.arguments == ["-c", "set -o pipefail; curl -fsSL 'https://chatgpt.com/codex/install.sh' | sh"])
        #expect(spec.stdin == nil)
    }

    @Test func installFailureKinds() async {
        func run(_ result: CommandResult, disk: Int = 100) async -> [ConnectStep] {
            let r = FakeRunner()
            r.onRun = { _, _ in result }
            return await steps(connector(r, disk: disk), .claude)
        }
        #expect(await run(CommandResult(exitCode: 6, stderr: "curl: (6) Could not resolve host")).last == .failed(.noInternet))
        #expect(await run(CommandResult(exitCode: 1, stderr: "execution error: User canceled. (-128)")).last == .failed(.installCancelled))
        #expect(await run(CommandResult(exitCode: 2, stderr: "disk exploded")).last == .failed(.installFailed(detail: "disk exploded")))
        #expect(await run(CommandResult(exitCode: 0)).last == .failed(.installFailed(detail: "The add-on was not found after installing.")))
        let low = await run(CommandResult(exitCode: 0), disk: 1)
        #expect(low == [.checking, .failed(.notEnoughDisk(neededGB: 2))])
    }

    @Test func installTimeoutIsReported() async {
        let r = FakeRunner()
        r.onRun = { _, _ in throw ReaderError.timeout }
        let s = await steps(connector(r), .claude)
        #expect(s.last == .failed(.installFailed(detail: "The install took too long.")))
    }

    @Test func loginNotFinished() async {
        let r = FakeRunner(executables: [claudePath])
        r.onRun = { _, _ in CommandResult(exitCode: 1) } // login exits without a saved sign-in
        let s = await steps(connector(r), .claude)
        #expect(s == [.checking, .waitingForLogin, .failed(.loginNotFinished)])
    }

    @Test func loginTimeoutIsLoginNotFinished() async {
        let r = FakeRunner(executables: [claudePath])
        r.onRun = { _, _ in throw ReaderError.timeout }
        let s = await steps(connector(r), .claude)
        #expect(s.last == .failed(.loginNotFinished))
    }

    @Test func geminiReportsDownloadPageThenAppThenLogin() async {
        let agy = "/Applications/Gemini.app/Contents/Helpers/agy"
        let r = FakeRunner()
        let looks = Counter()
        r.onRun = { _, _ in okAnswer }
        // The app "appears" on the 3rd look; the sign-in on the 3rd look at the sign-in folder.
        let c = PlanConnector(runner: AppearingRunner(base: r, appPath: agy, appearsAfter: 3, signInAfter: 3, counter: looks),
                              home: home, timing: .init(), freeDiskGB: { 100 }, sleep: { _ in }, searchPath: "")
        let e = await events(c, .gemini)
        #expect(e.compactMap(\.milestone) == [.downloadPageOpened, .appFound, .loggedIn])
        #expect(e.map(\.step).first == .checking)
        #expect(e.last?.step == .ready(recipeID: "gemini"))
        #expect(e.contains { $0.step == .testing })
        #expect(r.opened == [URL(string: "https://antigravity.google/download")!])
    }

    @Test func geminiAppAlreadyThereSkipsDownloadPage() async {
        let r = FakeRunner(executables: ["/Users/tester/.local/bin/agy"])
        let looks = Counter()
        r.onRun = { _, _ in okAnswer }
        let c = PlanConnector(runner: SigningInRunner(base: r, counter: looks, after: 3), home: home, timing: .init(),
                              freeDiskGB: { 100 }, sleep: { _ in }, searchPath: "")
        let e = await events(c, .gemini)
        #expect(e.compactMap(\.milestone) == [.appFound, .loggedIn])
        #expect(e.last?.step == .ready(recipeID: "gemini"))
        #expect(r.opened.isEmpty)
    }

    @Test func geminiLoginTimesOutWithPlainMilestone() async {
        let r = FakeRunner(executables: ["/Users/tester/.local/bin/agy"])
        let e = await events(connector(r), .gemini)
        #expect(e.compactMap(\.milestone) == [.appFound, .timedOut])
        #expect(e.last?.step == .failed(.loginNotFinished))
    }

    @Test func geminiAppNeverArrivesTimesOutWhileDownloading() async {
        let r = FakeRunner()
        let e = await events(connector(r), .gemini)
        #expect(e.compactMap(\.milestone) == [.downloadPageOpened, .timedOut])
        guard case .failed(.installFailed) = e.last?.step else { Issue.record("expected installFailed"); return }
    }

    @Test func geminiWaitCanBeStoppedAtOnce() async {
        let r = FakeRunner(executables: ["/Users/tester/.local/bin/agy"])
        let stop = ConnectStopToken()
        let polls = Counter()
        var timing = PlanConnector.Timing()
        timing.loginTimeout = 1000
        timing.pollInterval = 1
        let c = PlanConnector(runner: r, home: home, timing: timing, freeDiskGB: { 100 },
                              sleep: { _ in polls.bump(); if polls.value == 3 { stop.stop() } }, searchPath: "")
        let e = await events(c, .gemini, stop: stop)
        #expect(e.last?.milestone == .stopped)
        #expect(polls.value == 3)
        #expect(!e.contains { $0.step == .testing })
    }

    // MARK: Test step

    @Test func testFailureKeepsDetailAndTriesNextModel() async {
        let r = FakeRunner(files: ["/Users/tester/.codex/auth.json"],
                           executables: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"])
        let seenModels = Counter()
        r.onRun = { _, spec in
            seenModels.bump()
            // The plan refuses the first model, accepts the second.
            return spec.arguments.contains("gpt-5.6-terra") ? CommandResult(exitCode: 1, stderr: "model not available")
                                                           : okAnswer
        }
        let s = await steps(connector(r), .chatGPT)
        #expect(s == [.checking, .testing, .ready(recipeID: "codex")])
        #expect(seenModels.value == 2)
    }

    @Test func testFailsWhenNoAnswerSaysOK() async {
        let r = FakeRunner(files: ["/Users/tester/.claude/.credentials.json"], executables: [claudePath])
        r.onRun = { _, _ in CommandResult(exitCode: 0, stdout: "I cannot comply") }
        let s = await steps(connector(r), .claude)
        guard case .failed(.testFailed(let detail)) = s.last else { Issue.record("expected testFailed"); return }
        #expect(detail.contains("I cannot comply"))
    }

    @Test func notLoggedInOutputMeansLoginNotFinished() async {
        let r = FakeRunner(files: ["/Users/tester/.claude/.credentials.json"], executables: [claudePath])
        r.onRun = { _, _ in CommandResult(exitCode: 1, stdout: "Not logged in. Please run /login") }
        let s = await steps(connector(r), .claude)
        #expect(s.last == .failed(.loginNotFinished))
        #expect(r.commands.count == 1)
    }

    @Test func claudeRunsWithoutAPIKeyEnvironment() async {
        let r = FakeRunner(executables: [claudePath])
        r.onRun = { _, _ in CommandResult(exitCode: 1) }
        _ = await steps(connector(r), .claude)
        #expect(r.commands[0].removedEnvironment.contains("ANTHROPIC_API_KEY"))
    }

    // MARK: Safe stop

    @Test func stopDuringInstallLetsTheInstallFinishThenReportsStopped() async {
        let stop = ConnectStopToken()
        let r = FakeRunner()
        let finished = Counter()
        r.onRun = { fake, spec in
            if spec.executable.path == "/bin/bash" {
                stop.stop() // the user presses Stop while the installer is running
                Thread.sleep(forTimeInterval: 0.05)
                fake.addExecutable(claudePath) // the installer still completes everything
                finished.bump()
            }
            return okAnswer
        }
        let e = await events(connector(r), .claude, stop: stop)
        #expect(finished.value == 1)
        #expect(e.last?.milestone == .stopped)
        #expect(e.last?.step == .failed(.installCancelled))
        #expect(r.commands.count == 1) // nothing after the install: no login, no test
        #expect(r.isExecutable(claudePath)) // the tool is whole, not half-installed
    }

    @Test func stopBeforeInstallStartsRunsNothing() async {
        let stop = ConnectStopToken()
        stop.stop()
        let r = FakeRunner()
        let e = await events(connector(r), .claude, stop: stop)
        #expect(r.commands.isEmpty)
        #expect(e.last?.milestone == .stopped)
    }

    @Test func stopDuringLoginEndsAtOnce() async {
        let stop = ConnectStopToken()
        let r = FakeRunner(executables: [claudePath])
        r.onRun = { _, spec in
            if spec.arguments == ["auth", "login"] { stop.stop() } // login waits for the browser; Stop pressed
            return CommandResult(exitCode: 0)
        }
        let e = await events(connector(r), .claude, stop: stop)
        #expect(e.last?.milestone == .stopped)
        #expect(!e.contains { $0.step == .testing })
        #expect(r.commands.count == 1)
    }

    @Test func stopDuringTestReportsStopped() async {
        let stop = ConnectStopToken()
        let r = FakeRunner(files: ["/Users/tester/.claude/.credentials.json"], executables: [claudePath])
        r.onRun = { _, _ in stop.stop(); return okAnswer }
        let e = await events(connector(r), .claude, stop: stop)
        #expect(e.last?.milestone == .stopped)
        #expect(!e.contains { if case .ready = $0.step { true } else { false } })
    }

    @Test func notStoppedHasNoStoppedEvent() async {
        let r = FakeRunner(files: ["/Users/tester/.claude/.credentials.json"], executables: [claudePath])
        r.onRun = { _, _ in okAnswer }
        let e = await events(connector(r), .claude)
        #expect(e.allSatisfy { $0.milestone == nil })
    }

    // MARK: Password hint and recovery

    @Test func passwordHintIsKnownBeforeConnect() {
        #expect(PlanConnectDescription.make(for: .claude).mayAskForMacPassword)
        #expect(PlanConnectDescription.make(for: .chatGPT).mayAskForMacPassword)
        #expect(!PlanConnectDescription.make(for: .gemini).mayAskForMacPassword)
        #expect(!PlanConnectDescription.make(for: .grok).mayAskForMacPassword)
        #expect(ConnectStep.installing(fraction: nil).mayAskForMacPassword)
        #expect(!ConnectStep.waitingForLogin.mayAskForMacPassword && !ConnectStep.testing.mayAskForMacPassword)
    }

    @Test func recoveryOffersAnotherWay() {
        var policy = ConnectRecoveryPolicy()
        #expect(policy.record(.planNotSupported, for: .grok) == .chooseAnotherWay)
        #expect(policy.record(.notEnoughDisk(neededGB: 2), for: .claude) == .chooseAnotherWay)
        #expect(policy.record(.noInternet, for: .claude) == .tryAgain)
        #expect(policy.record(.installCancelled, for: .claude) == .tryAgain)
        #expect(policy.record(.installFailed(detail: "x"), for: .claude) == .tryAgain)
        #expect(policy.record(.installFailed(detail: "y"), for: .claude) == .chooseAnotherWay) // failed twice
        #expect(policy.record(.installFailed(detail: "z"), for: .chatGPT) == .tryAgain) // per plan
        policy.reset(.claude)
        #expect(policy.record(.installFailed(detail: "x"), for: .claude) == .tryAgain)
        #expect(policy.record(.loginNotFinished, for: .gemini) == .tryAgain)
        #expect(policy.record(.loginNotFinished, for: .gemini) == .tryAgain)
        #expect(policy.record(.loginNotFinished, for: .gemini) == .chooseAnotherWay)
    }

    @Test func needsAnotherWayKinds() {
        #expect(ConnectFailure.planNotSupported.needsAnotherWay)
        #expect(ConnectFailure.notEnoughDisk(neededGB: 2).needsAnotherWay)
        #expect(!ConnectFailure.testFailed(detail: "").needsAnotherWay)
    }

    // MARK: Mac check

    @Test(arguments: [
        (8, LocalModelAdvice.Tier.tooSlow), (15, .tooSlow), (16, .small), (20, .small), (24, .good),
        (32, .good), (48, .good), (64, .great), (128, .great),
    ])
    func tiers(memory: Int, tier: LocalModelAdvice.Tier) {
        #expect(LocalModelAdvice.advise(for: MacCapability(chipName: "", memoryGB: memory, freeDiskGB: 500)).tier == tier)
    }

    @Test func sizesAndDisk() {
        let small = LocalModelAdvice.advise(for: MacCapability(chipName: "Apple M2", memoryGB: 16, freeDiskGB: 3))
        #expect(small.suggestedSize == "4–8B" && small.diskIsShort && small.diskNeededGB > 3)
        let good = LocalModelAdvice.advise(for: MacCapability(chipName: "Apple M5", memoryGB: 32, freeDiskGB: 100))
        #expect(good.suggestedSize == "9B" && !good.diskIsShort)
        let slow = LocalModelAdvice.advise(for: MacCapability(chipName: "", memoryGB: 8, freeDiskGB: 0))
        #expect(slow.suggestedSize.isEmpty && slow.diskNeededGB == 0 && !slow.diskIsShort)
        #expect(LocalModelAdvice.advise(for: MacCapability(chipName: "", memoryGB: 64, freeDiskGB: 10)).diskIsShort)
    }

    @Test func currentMacReadsSomething() {
        let mac = MacCapability.current()
        #expect(mac.memoryGB > 0)
    }
}

/// A counter shared with the engine's task.
private final class Counter: @unchecked Sendable { // all state behind `lock`
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

/// Wraps a fake so `fileExists` for the Gemini sign-in folder starts answering true after `after` looks.
private struct SigningInRunner: CommandRunner {
    let base: FakeRunner
    let counter: Counter
    let after: Int
    func run(_ spec: SubprocessSpec) async throws -> CommandResult { try await base.run(spec) }
    func openInBrowser(_ url: URL) async throws { try await base.openInBrowser(url) }
    func isExecutable(_ path: String) -> Bool { base.isExecutable(path) }
    func fileExists(_ path: String) -> Bool {
        guard path.hasSuffix("/.gemini") else { return base.fileExists(path) }
        counter.bump()
        return counter.value >= after
    }
}

/// Gemini fake: the app's tool appears after `appearsAfter` looks, the sign-in folder after `signInAfter` looks.
private struct AppearingRunner: CommandRunner {
    let base: FakeRunner
    let appPath: String
    let appearsAfter: Int
    let signInAfter: Int
    let counter: Counter
    private let appLooks = Counter()
    init(base: FakeRunner, appPath: String, appearsAfter: Int, signInAfter: Int, counter: Counter) {
        self.base = base; self.appPath = appPath; self.appearsAfter = appearsAfter
        self.signInAfter = signInAfter; self.counter = counter
    }
    func run(_ spec: SubprocessSpec) async throws -> CommandResult { try await base.run(spec) }
    func openInBrowser(_ url: URL) async throws { try await base.openInBrowser(url) }
    func isExecutable(_ path: String) -> Bool {
        guard path == appPath else { return base.isExecutable(path) }
        appLooks.bump()
        return appLooks.value > appearsAfter
    }
    func fileExists(_ path: String) -> Bool {
        guard path.hasSuffix("/.gemini") else { return base.fileExists(path) }
        counter.bump()
        return counter.value >= signInAfter && appLooks.value > appearsAfter
    }
}
