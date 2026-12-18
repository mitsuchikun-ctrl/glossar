import Foundation

// Official sources, checked 2026-12-11 (every install and login value below comes from these pages):
// - Claude Code: install  `curl -fsSL https://claude.ai/install.sh | bash` (native installer, no Node needed);
//   login `claude auth login` opens the browser; `claude auth status` exits 0 when logged in.
//     https://code.claude.com/docs/en/setup   https://code.claude.com/docs/en/cli-reference
// - Codex (ChatGPT plan): install `curl -fsSL https://chatgpt.com/codex/install.sh | sh`;
//   `codex login` with no flags opens the browser for the ChatGPT sign-in; credentials land in ~/.codex/auth.json.
//     https://learn.chatgpt.com/docs/codex/cli   https://developers.openai.com/codex/auth
//   (The tool may also already live inside ChatGPT.app; `SubscriptionTool.locate` finds it first.)
// - Gemini (Antigravity `agy`): the tool ships inside the Gemini Mac app (Gemini.app/Contents/Helpers/agy), so the
//   method is "open the download page, wait for the app" (`.macApp`); the vendor's script also exists
//   (`curl -fsSL https://antigravity.google/cli/install.sh | bash`) but is not used. The docs describe login only as a first-run choice inside the interactive CLI
//   ("Google OAuth" opens the browser) and say the Antigravity App shares credentials with the CLI, so there is NO
//   hand-checked non-interactive login command. Method: "open download page": the engine opens the vendor's
//   download page and waits for the sign-in to appear (`looksSignedIn`), then tests.
//     https://antigravity.google/docs/cli/install   https://antigravity.google/download

extension PlanConnectDescription {
    /// The hand-checked way to connect `plan`.
    public static func make(for plan: AIPlan) -> PlanConnectDescription {
        switch plan {
        case .chatGPT:
            return PlanConnectDescription(
                plan: plan, tool: .codex,
                install: .officialScript(url: URL(string: "https://chatgpt.com/codex/install.sh")!),
                login: .toolCommand(arguments: ["login"]),
                loginPage: URL(string: "https://chatgpt.com/")!)
        case .claude:
            return PlanConnectDescription(
                plan: plan, tool: .claudeCode,
                install: .officialScript(url: URL(string: "https://claude.ai/install.sh")!),
                login: .toolCommand(arguments: ["auth", "login"]),
                loginPage: URL(string: "https://claude.ai/login")!)
        case .gemini:
            return PlanConnectDescription(
                plan: plan, tool: .gemini,
                install: .macApp(appName: "Gemini", downloadPage: URL(string: "https://antigravity.google/download")!),
                login: .insideApp(appName: "Gemini"),
                loginPage: URL(string: "https://antigravity.google/download")!)
        case .grok:
            return PlanConnectDescription(plan: plan, tool: nil, install: .notAvailable, login: .notAvailable, loginPage: nil)
        case .doubao:
            // Official page: https://www.doubao.com/work/docs/zh-cn/doubao-cli (`npm install -g '@bytedance/doubao-cli'`,
            // needs Node.js 18+; `doubao login` shows a QR code; `doubao auth status --verify`). Needs a real-account
            // test by the owner. Runs through `PlanConnector.driveDoubao`.
            return PlanConnectDescription(
                plan: plan, tool: nil, install: .npmPackage(name: "@bytedance/doubao-cli"),
                login: .toolCommand(arguments: ["login"]), loginPage: URL(string: "https://www.doubao.com/")!)
        }
    }
}

// MARK: Stop, milestones, password hint, recovery

/// Asks a running connect to stop safely. A running install step is never killed (that could leave a half-installed
/// tool): it finishes, then the connect ends with `ConnectMilestone.stopped`. Login waits and the test stop at once.
public final class ConnectStopToken: @unchecked Sendable { // all state is behind `lock`
    private let lock = NSLock()
    private var requested = false
    private var handlers: [Int: @Sendable () -> Void] = [:]
    private var nextID = 0

    public init() {}

    public var isRequested: Bool { lock.withLock { requested } }

    public func stop() {
        let toCall: [@Sendable () -> Void] = lock.withLock {
            requested = true
            return Array(handlers.values)
        }
        for handler in toCall { handler() }
    }

    func observe(_ handler: @escaping @Sendable () -> Void) -> Int {
        let (id, already): (Int, Bool) = lock.withLock {
            nextID += 1
            handlers[nextID] = handler
            return (nextID, requested)
        }
        if already { handler() }
        return id
    }

    func remove(_ id: Int) { lock.withLock { _ = handlers.removeValue(forKey: id) } }
}

/// A named moment inside a connect, carried by `ConnectProgress.milestone` (nil on ordinary step events).
/// `ConnectStep` itself is unchanged so existing exhaustive switches keep compiling.
public enum ConnectMilestone: Sendable, Equatable {
    /// Gemini: the vendor's download page is open in the browser (while the app is missing). Step: `.installing`.
    case downloadPageOpened
    /// Gemini: the app (or its tool) is on this Mac. Step: `.waitingForLogin`.
    case appFound
    /// Doubao: the system installer for Node.js is open; the user clicks through it. Step: `.installing`.
    case systemInstallerOpened
    /// A sign-in code (QR) the tool printed, as monospaced text to show. Step: `.waitingForLogin`.
    case signInCode(String)
    /// The plan's login now looks done. Step: `.waitingForLogin`; `.testing` follows.
    case loggedIn
    /// The wait for the app (step `.installing`, then `.failed(.installFailed)`) or for the login (step
    /// `.waitingForLogin`, then `.failed(.loginNotFinished)`) ran out; the failure event follows. Show a plain
    /// "still waiting" message and Try Again.
    case timedOut
    /// Stopped on the user's request (after a running install finished). Step: `.failed(.installCancelled)`, which
    /// is terminal; show "Setup stopped.", not an error.
    case stopped
}

extension ConnectProgress {
    /// Set on the extra events described by `ConnectMilestone`; nil otherwise. (Stored in a side field so the
    /// memberwise `init(plan:step:)` still works.)
    public init(plan: AIPlan, step: ConnectStep, milestone: ConnectMilestone?) {
        self.init(plan: plan, step: step)
        self.milestone = milestone
    }
}

extension ConnectStep {
    /// True while macOS itself may show its password window (the install). Lets the UI say
    /// "Your Mac may ask for its password." before the step starts.
    public var mayAskForMacPassword: Bool {
        if case .installing = self { return true }
        return false
    }
}

extension PlanConnectDescription {
    /// True when connecting may need an install that makes macOS ask for the password. Shown before Connect.
    public var mayAskForMacPassword: Bool {
        switch install {
        case .officialScript, .npmPackage: true
        case .macApp, .notAvailable: false
        }
    }
}

extension ConnectFailure {
    /// Failing again will not help: offer "Choose another way" at once.
    public var needsAnotherWay: Bool {
        switch self {
        case .planNotSupported, .notEnoughDisk: true
        case .installFailed, .installCancelled, .loginNotFinished, .testFailed, .noInternet: false
        }
    }
}

/// What the UI offers after a failure.
public enum ConnectRecovery: Sendable, Equatable {
    case tryAgain
    /// Show "Choose another way" (local model, another plan, API key) next to Try Again.
    case chooseAnotherWay
}

/// Counts failures per plan: unrecoverable ones, or the same kind twice (install, test) or three times (login),
/// lead to "Choose another way". Offline and cancelled password windows always stay "Try Again".
public struct ConnectRecoveryPolicy: Sendable, Equatable {
    private var counts: [AIPlan: [String: Int]] = [:]

    public init() {}

    public mutating func record(_ failure: ConnectFailure, for plan: AIPlan) -> ConnectRecovery {
        if failure.needsAnotherWay { return .chooseAnotherWay }
        let kind: String
        let limit: Int
        switch failure {
        case .installFailed: kind = "install"; limit = 2
        case .testFailed: kind = "test"; limit = 2
        case .loginNotFinished: kind = "login"; limit = 3
        default: return .tryAgain
        }
        let count = (counts[plan]?[kind] ?? 0) + 1
        counts[plan, default: [:]][kind] = count
        return count >= limit ? .chooseAnotherWay : .tryAgain
    }

    /// Call after a successful connect.
    public mutating func reset(_ plan: AIPlan) { counts[plan] = nil }
}

/// A connector that can be stopped safely. `PlanConnector` is one; fakes may be too.
public protocol StoppablePlanConnecting: PlanConnecting {
    func connect(_ plan: AIPlan, stop: ConnectStopToken) -> AsyncStream<ConnectProgress>
}

/// The real connect engine. All effects go through `runner`; nothing here sees document text.
public struct PlanConnector: StoppablePlanConnecting {
    /// Waits and limits, injectable so tests run instantly.
    public struct Timing: Sendable {
        public var installTimeout: TimeInterval = 300
        public var loginTimeout: TimeInterval = 300
        public var pollInterval: TimeInterval = 2
        public var testTimeout: TimeInterval = 90
        public init() {}
    }

    public let runner: any CommandRunner
    public let home: URL
    let timing: Timing
    let freeDiskGB: @Sendable () -> Int
    let sleep: @Sendable (TimeInterval) async -> Void
    let searchPath: String?

    /// Space the install needs (the tools are a few hundred MB; this leaves room).
    static let installDiskGB = 2
    /// The most models tried in the quiet test when the plan refuses one.
    static let maxTestModels = 3

    public init(runner: any CommandRunner, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(runner: runner, home: home, timing: Timing(),
                  freeDiskGB: { MacCapability.current().freeDiskGB },
                  sleep: { seconds in _ = try? await Task.sleep(for: .seconds(seconds)) },
                  searchPath: ProcessInfo.processInfo.environment["PATH"])
    }

    init(runner: any CommandRunner, home: URL, timing: Timing, freeDiskGB: @escaping @Sendable () -> Int,
         sleep: @escaping @Sendable (TimeInterval) async -> Void, searchPath: String?) {
        self.runner = runner
        self.home = home
        self.timing = timing
        self.freeDiskGB = freeDiskGB
        self.sleep = sleep
        self.searchPath = searchPath
    }

    /// Ending the stream stops hard: a running install still finishes first (it never runs in this task), but
    /// nothing is reported. Use `connect(_:stop:)` to get "stopped" reported.
    public func connect(_ plan: AIPlan) -> AsyncStream<ConnectProgress> {
        connect(plan, stop: ConnectStopToken())
    }

    public func connect(_ plan: AIPlan, stop: ConnectStopToken) -> AsyncStream<ConnectProgress> {
        AsyncStream { continuation in
            let task = Task {
                await drive(plan, stop: stop) { step, milestone in
                    continuation.yield(ConnectProgress(plan: plan, step: step, milestone: milestone))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Steps

    private func locate(_ tool: SubscriptionTool) -> URL? {
        tool.locate(home: home, path: searchPath, isExecutable: runner.isExecutable)
    }

    private func signedIn(_ tool: SubscriptionTool) -> Bool {
        tool.looksSignedIn(home: home, fileExists: runner.fileExists)
    }

    func halted(_ stop: ConnectStopToken) -> Bool { Task.isCancelled || stop.isRequested }

    /// Runs `work` so that a stop request (or cancelling the caller) cancels it at once.
    func interruptible<T: Sendable>(_ stop: ConnectStopToken,
                                            _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task { try await work() }
        let id = stop.observe { task.cancel() }
        defer { stop.remove(id) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    enum PollResult { case met, timedOut, stopped }

    /// Calls `check` every poll interval until it is true, the time is up, or a stop is requested.
    func poll(timeout: TimeInterval, stop: ConnectStopToken, _ check: () -> Bool) async -> PollResult {
        let interval = timing.pollInterval
        let nap = sleep
        let rounds = max(1, Int(timeout / max(interval, 0.001)))
        for _ in 0..<rounds {
            if halted(stop) { return .stopped }
            if check() { return .met }
            try? await interruptible(stop) { await nap(interval) }
        }
        if halted(stop) { return .stopped }
        return check() ? .met : .timedOut
    }

    /// checking → (installing)* → (waitingForLogin)* → testing → ready | failed. A stop request ends with
    /// `.failed(.installCancelled)` + `.stopped`; cancelling the task (no token request) ends silently.
    func drive(_ plan: AIPlan, stop: ConnectStopToken = ConnectStopToken(),
               emit: (ConnectStep, ConnectMilestone?) -> Void) async {
        func reportStop() { if stop.isRequested { emit(.failed(.installCancelled), .stopped) } }
        let description = PlanConnectDescription.make(for: plan)
        emit(.checking, nil)
        if plan == .doubao { return await driveDoubao(description, stop: stop, emit: emit) }
        guard let tool = description.tool else { return emit(.failed(.planNotSupported), nil) }

        var found = locate(tool)
        if found == nil {
            let failure = await install(description, tool: tool, stop: stop, emit: emit)
            if halted(stop) { return reportStop() } // the install (if any) finished completely before this point
            if let failure { return emit(.failed(failure), nil) }
            found = locate(tool)
            guard found != nil else {
                return emit(.failed(.installFailed(detail: "The add-on was not found after installing.")), nil)
            }
        }
        guard let executable = found else { return }

        if !signedIn(tool) {
            let failure = await login(description, tool: tool, executable: executable, stop: stop, emit: emit)
            if halted(stop) { return reportStop() }
            if let failure { return emit(.failed(failure), nil) }
        }

        emit(.testing, nil)
        let failure = await test(description, tool: tool, executable: executable, stop: stop)
        if halted(stop) { return reportStop() }
        if let failure { emit(.failed(failure), nil) } else { emit(.ready(recipeID: tool.recipeID), nil) }
    }

    /// nil = installed (or stopped: the caller checks). The install command itself runs outside this task, so
    /// stopping can never cut it half-way: it is awaited to its end.
    private func install(_ d: PlanConnectDescription, tool: SubscriptionTool, stop: ConnectStopToken,
                         emit: (ConnectStep, ConnectMilestone?) -> Void) async -> ConnectFailure? {
        if case .notAvailable = d.install { return .planNotSupported }
        let free = freeDiskGB()
        if free > 0 && free < Self.installDiskGB { return .notEnoughDisk(neededGB: Self.installDiskGB) }
        if halted(stop) { return nil } // before anything started
        emit(.installing(fraction: nil), nil)
        let temp = FileManager.default.temporaryDirectory
        let runner = self.runner
        do {
            switch d.install {
            case .officialScript(let url):
                // A fixed vendor URL in a fixed command line: no user or document text ever reaches the shell.
                // `pipefail` makes a failed download show up as curl's exit code instead of an empty script.
                let shell = url.host == "chatgpt.com" ? "sh" : "bash"
                let line = "set -o pipefail; curl -fsSL '\(url.absoluteString)' | \(shell)"
                let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", line],
                                          workingDirectory: temp, timeout: timing.installTimeout)
                let result = try await Task.detached { try await runner.run(spec) }.value
                return Self.installFailure(from: result)
            case .macApp(let appName, let page):
                if !appIsInstalled(appName) {
                    try await runner.openInBrowser(page)
                    emit(.installing(fraction: nil), .downloadPageOpened)
                }
                let outcome = await poll(timeout: timing.installTimeout, stop: stop) { locate(tool) != nil }
                if outcome == .timedOut { emit(.installing(fraction: nil), .timedOut) }
                return outcome == .timedOut ? .installFailed(detail: "The download was not finished in time.") : nil
            case .npmPackage(let name):
                guard let npm = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"].first(where: runner.isExecutable) else {
                    return .installFailed(detail: "npm was not found.")
                }
                let spec = SubprocessSpec(executable: URL(fileURLWithPath: npm), arguments: ["install", "-g", name],
                                          workingDirectory: temp, timeout: timing.installTimeout)
                let result = try await Task.detached { try await runner.run(spec) }.value
                return Self.installFailure(from: result)
            case .notAvailable:
                return .planNotSupported
            }
        } catch is CancellationError {
            return nil
        } catch ReaderError.timeout {
            return .installFailed(detail: "The install took too long.")
        } catch {
            return .installFailed(detail: String(describing: error))
        }
    }

    static func installFailure(from result: CommandResult) -> ConnectFailure? {
        if result.exitCode == 0 { return nil }
        let err = result.stderr.lowercased()
        if err.contains("user canceled") || err.contains("user cancelled") || err.contains("(-128)") { return .installCancelled }
        if result.exitCode == 6 || result.exitCode == 7 || err.contains("could not resolve host")
            || err.contains("network is unreachable") || err.contains("internet connection appears to be offline") {
            return .noInternet
        }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .installFailed(detail: String(detail.prefix(300)))
    }

    /// Folders where the vendor's Mac app may live (Gemini's app is "Gemini" today, "Antigravity" before).
    private func appIsInstalled(_ appName: String) -> Bool {
        let names = Set([appName, "Gemini", "Antigravity"])
        let roots = ["/Applications", home.appendingPathComponent("Applications").path]
        return names.contains { name in roots.contains { runner.fileExists("\($0)/\(name).app") } }
    }

    /// nil = signed in (looks like it), or stopped (the caller checks).
    private func login(_ d: PlanConnectDescription, tool: SubscriptionTool, executable: URL, stop: ConnectStopToken,
                       emit: (ConnectStep, ConnectMilestone?) -> Void) async -> ConnectFailure? {
        switch d.login {
        case .notAvailable:
            return .planNotSupported
        case .toolCommand(let arguments):
            emit(.waitingForLogin, nil)
            // The tool opens the plan's normal login page in the browser itself and exits when it is done.
            let spec = SubprocessSpec(
                executable: executable, arguments: arguments, workingDirectory: FileManager.default.temporaryDirectory,
                removedEnvironment: tool == .claudeCode ? ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"] : [],
                timeout: timing.loginTimeout)
            let runner = self.runner
            do {
                let result = try await interruptible(stop) { try await runner.run(spec) }
                if halted(stop) { return nil }
                return result.exitCode == 0 || signedIn(tool) ? nil : .loginNotFinished
            } catch is CancellationError {
                return nil
            } catch {
                return .loginNotFinished
            }
        case .insideApp(let appName):
            // Progress is reported as it happens: page opened → app found → logged in. Never a silent wait.
            emit(.waitingForLogin, nil)
            var appSeen = locate(tool) != nil || appIsInstalled(appName)
            if appSeen {
                emit(.waitingForLogin, .appFound)
            } else if let page = d.loginPage {
                do { try await runner.openInBrowser(page) } catch { return .loginNotFinished }
                emit(.waitingForLogin, .downloadPageOpened)
            }
            let outcome = await poll(timeout: timing.loginTimeout, stop: stop) {
                if !appSeen && (locate(tool) != nil || appIsInstalled(appName)) {
                    appSeen = true
                    emit(.waitingForLogin, .appFound)
                }
                return signedIn(tool)
            }
            switch outcome {
            case .met:
                emit(.waitingForLogin, .loggedIn)
                return nil
            case .stopped:
                return nil
            case .timedOut:
                emit(.waitingForLogin, .timedOut)
                return .loginNotFinished
            }
        }
    }

    /// The quiet "Reply with OK" through the same spec builder the real answers use, in an empty temp folder.
    private func test(_ d: PlanConnectDescription, tool: SubscriptionTool, executable: URL,
                      stop: ConnectStopToken) async -> ConnectFailure? {
        let folder: URL
        do { folder = try SubscriptionProvider.makeWorkDirectory() } catch {
            return .testFailed(detail: String(describing: error))
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = ModelRequest(system: "", turns: [ChatTurn(role: .user, text: d.testPrompt)], kind: .ask,
                                   question: d.testPrompt, quote: nil)
        var detail = ""
        var needsLogin = false
        let runner = self.runner
        for model in tool.suggestedModels.prefix(Self.maxTestModels) {
            if halted(stop) { return nil }
            do {
                let spec = try tool.makeSpec(executable: executable, model: model, request: request,
                                             workDirectory: folder, timeout: timing.testTimeout)
                let result = try await interruptible(stop) { try await runner.run(spec) }
                if halted(stop) { return nil }
                if result.exitCode == 0, result.stdout.range(of: "\\bOK\\b", options: .regularExpression) != nil { return nil }
                let text = result.stdout + "\n" + result.stderr
                detail = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
                let lower = text.lowercased()
                needsLogin = ["not logged in", "please run /login", "log in", "login required", "401", "unauthorized"]
                    .contains { lower.contains($0) }
                if needsLogin { break } // another model won't help
            } catch is CancellationError {
                return nil
            } catch ReaderError.timeout {
                detail = "The test took too long."
            } catch {
                detail = String(describing: error)
            }
        }
        return needsLogin ? .loginNotFinished : .testFailed(detail: detail)
    }
}

/// `CommandRunner` on the real Mac: `ProcessRunner` for commands, `/usr/bin/open` for the browser. Never opens
/// a shell for anything except the fixed official install lines the connector builds.
public struct ProcessCommandRunner: CommandRunner {
    public init() {}

    public func run(_ spec: SubprocessSpec) async throws -> CommandResult {
        var out = ""
        do {
            for try await line in ProcessRunner().launch(spec) { out += line + "\n" }
            return CommandResult(exitCode: 0, stdout: out)
        } catch let failure as SubprocessFailure {
            return CommandResult(exitCode: failure.exitCode, stdout: out, stderr: failure.stderr)
        }
    }

    public func runStreaming(_ spec: SubprocessSpec, onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
        var out = ""
        do {
            for try await line in ProcessRunner().launch(spec) { out += line + "\n"; onLine(line) }
            return CommandResult(exitCode: 0, stdout: out)
        } catch let failure as SubprocessFailure {
            return CommandResult(exitCode: failure.exitCode, stdout: out, stderr: failure.stderr)
        }
    }

    public func openInBrowser(_ url: URL) async throws {
        guard url.scheme == "https" || url.scheme == "http" else { throw ReaderError.toolNotLaunchable("open") }
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: "/usr/bin/open"), arguments: [url.absoluteString],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 15)
        for try await _ in ProcessRunner().launch(spec) {}
    }

    public func isExecutable(_ path: String) -> Bool { FileManager.default.isExecutableFile(atPath: path) }

    public func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
}
