import Foundation

// One-click Connect for 豆包 (Doubao CLI). Official page: https://www.doubao.com/work/docs/zh-cn/doubao-cli
//   Node.js 18+ → `npm install -g '@bytedance/doubao-cli'` → `doubao login` (QR scan) → `doubao auth status --verify`.
//   One question: `doubao -C <empty folder> --permission-mode ask_always -p <prompt>` (never always_allow).
// NEEDS A REAL-ACCOUNT TEST by the owner: the login output, `auth status --verify` and that `-p` never stops to
// ask for permission were read from the docs, not run.

extension PlanConnector {
    static let doubaoPackage = "@bytedance/doubao-cli"
    static let npmRegistry = "https://registry.npmjs.org/"
    static let minNodeMajor = 18

    func driveDoubao(_ description: PlanConnectDescription, stop: ConnectStopToken,
                     emit: (ConnectStep, ConnectMilestone?) -> Void) async {
        func reportStop() { if stop.isRequested { emit(.failed(.installCancelled), .stopped) } }
        guard let entry = AIAppCatalog.entry(id: "doubao-cli") else { return emit(.failed(.planNotSupported), nil) }

        var program = AIAppSetUp.locateProgram(entry, home: home, path: searchPath, isExecutable: runner.isExecutable)
        if program == nil {
            let failure = await installDoubao(stop: stop, emit: emit)
            if halted(stop) { return reportStop() }
            if let failure { return emit(.failed(failure), nil) }
            program = AIAppSetUp.locateProgram(entry, home: home, path: searchPath, isExecutable: runner.isExecutable)
            guard program != nil else {
                return emit(.failed(.installFailed(detail: "The add-on was not found after installing.")), nil)
            }
        }
        guard let program else { return }

        if !(await doubaoSignedIn(program)) {
            emit(.waitingForLogin, nil)
            let signedIn = await signInDoubao(entry, program: program, stop: stop, emit: emit)
            if halted(stop) { return reportStop() }
            if !signedIn { return emit(.failed(.loginNotFinished), nil) }
        }

        emit(.testing, nil)
        let failure = await testDoubao(entry, program: program, prompt: description.testPrompt, stop: stop)
        if halted(stop) { return reportStop() }
        if let failure { emit(.failed(failure), nil) } else { emit(.ready(recipeID: entry.id), nil) }
    }

    // MARK: Install

    /// Node.js (when missing or older than 18), then the package. nil = done (or stopped: the caller checks).
    private func installDoubao(stop: ConnectStopToken, emit: (ConnectStep, ConnectMilestone?) -> Void) async -> ConnectFailure? {
        let free = freeDiskGB()
        if free > 0 && free < Self.installDiskGB { return .notEnoughDisk(neededGB: Self.installDiskGB) }
        if halted(stop) { return nil }
        emit(.installing(fraction: nil), nil)

        var node = await usableNode()
        if node == nil {
            if let failure = await installNode(stop: stop, emit: emit) { return failure }
            if halted(stop) { return nil }
            node = await usableNode()
        }
        guard let node else { return .installFailed(detail: "Node.js was not found after installing.") }

        // npm sits next to node; PATH starts with that folder so npm finds its node.
        let nodeFolder = (node as NSString).deletingLastPathComponent
        let npm = nodeFolder + "/npm"
        guard runner.isExecutable(npm) else { return .installFailed(detail: "npm was not found.") }
        let prefix = home.appendingPathComponent(".npm-global").path // no password needed, whoever owns /usr/local
        let spec = SubprocessSpec(
            executable: URL(fileURLWithPath: npm),
            arguments: ["install", "-g", Self.doubaoPackage, "--registry=\(Self.npmRegistry)", "--prefix", prefix],
            workingDirectory: FileManager.default.temporaryDirectory,
            environment: ["PATH": nodeFolder + ":" + SubscriptionTool.searchPath(existing: searchPath, home: home)],
            timeout: timing.installTimeout)
        let runner = self.runner
        do {
            let result = try await Task.detached { try await runner.run(spec) }.value
            return Self.installFailure(from: result)
        } catch ReaderError.timeout {
            return .installFailed(detail: "The install took too long.")
        } catch {
            return .installFailed(detail: String(describing: error))
        }
    }

    /// A node of version 18 or newer, or nil.
    private func usableNode() async -> String? {
        guard let node = NodeLocator.find(home: home, isExecutable: runner.isExecutable) else { return nil }
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: node), arguments: ["--version"],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 15)
        guard let result = try? await runner.run(spec), result.exitCode == 0,
              let major = NodeLocator.majorVersion(result.stdout), major >= Self.minNodeMajor else { return nil }
        return node
    }

    /// Node.js the official way, without Terminal: nodejs.org's own macOS installer (.pkg), checked and opened with
    /// the system installer. The user clicks through it (macOS may ask for the Mac's password).
    private func installNode(stop: ConnectStopToken, emit: (ConnectStep, ConnectMilestone?) -> Void) async -> ConnectFailure? {
        let temp = FileManager.default.temporaryDirectory
        func curl(_ args: [String]) -> SubprocessSpec {
            SubprocessSpec(executable: URL(fileURLWithPath: "/usr/bin/curl"), arguments: ["-fsSL"] + args,
                           workingDirectory: temp, timeout: timing.installTimeout)
        }
        do {
            let index = try await runner.run(curl(["https://nodejs.org/dist/index.json"]))
            if index.exitCode != 0 { return Self.installFailure(from: index) ?? .noInternet }
            guard let version = NodeLocator.latestLTS(indexJSON: index.stdout),
                  let url = NodeLocator.pkgURL(version: version) else {
                return .installFailed(detail: "The Node.js version list was not readable.")
            }
            if halted(stop) { return nil }
            let folder = temp.appendingPathComponent("Glossar-node-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let pkg = folder.appendingPathComponent("node.pkg")
            let download = try await runner.run(curl(["-o", pkg.path, url.absoluteString]))
            if download.exitCode != 0 { return Self.installFailure(from: download) ?? .noInternet }
            if halted(stop) { return nil }
            let check = try await runner.run(SubprocessSpec(
                executable: URL(fileURLWithPath: "/usr/sbin/pkgutil"), arguments: ["--check-signature", pkg.path],
                workingDirectory: temp, timeout: 30))
            guard check.exitCode == 0, NodeLocator.isOfficialSignature(check.stdout) else {
                return .installFailed(detail: "The Node.js installer's signature was not the official one.")
            }
            // The system installer opens; the user clicks through it.
            let open = try await runner.run(SubprocessSpec(
                executable: URL(fileURLWithPath: "/usr/bin/open"), arguments: [pkg.path], workingDirectory: temp, timeout: 15))
            if open.exitCode != 0 { return .installFailed(detail: "The installer could not be opened.") }
            emit(.installing(fraction: nil), .systemInstallerOpened)
            let outcome = await poll(timeout: timing.installTimeout * 2, stop: stop) {
                NodeLocator.find(home: home, isExecutable: runner.isExecutable) != nil
            }
            if outcome == .timedOut { emit(.installing(fraction: nil), .timedOut) }
            return outcome == .timedOut ? .installFailed(detail: "Node.js was not installed in time.") : nil
        } catch is CancellationError {
            return nil
        } catch ReaderError.timeout {
            return .installFailed(detail: "The download took too long.")
        } catch {
            return .installFailed(detail: String(describing: error))
        }
    }

    // MARK: Sign-in and test

    /// `doubao auth status --verify` exits 0 when the account is signed in.
    private func doubaoSignedIn(_ program: String) async -> Bool {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: program), arguments: ["auth", "status", "--verify"],
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: 30)
        guard let result = try? await runner.run(spec) else { return false }
        return result.exitCode == 0
    }

    /// `doubao login` (QR code); the code goes to the sheet as text. True when the account is signed in afterwards.
    private func signInDoubao(_ entry: AIAppEntry, program: String, stop: ConnectStopToken,
                              emit: (ConnectStep, ConnectMilestone?) -> Void) async -> Bool {
        let runner = self.runner
        let codes = CodeRelay()
        let loginTask = Task { () -> Bool in
            let ok = await AIAppSignIn.start(entry: entry, program: program, runner: runner, timeout: timing.loginTimeout) { codes.set($0) }
            codes.finish()
            return ok
        }
        let id = stop.observe { loginTask.cancel() }
        defer { stop.remove(id) }
        var sent = ""
        // Show each new code as it appears, until the login command ends.
        while !codes.finished {
            if let code = codes.value, code != sent {
                sent = code
                emit(.waitingForLogin, .signInCode(code))
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        _ = await loginTask.value
        if halted(stop) { return false }
        return await doubaoSignedIn(program)
    }

    /// The quiet "Reply with OK" with the same arguments the real answers use, in an empty work folder.
    private func testDoubao(_ entry: AIAppEntry, program: String, prompt: String, stop: ConnectStopToken) async -> ConnectFailure? {
        let folder: URL
        do { folder = try SubscriptionProvider.makeWorkDirectory() } catch { return .testFailed(detail: String(describing: error)) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let recipe = AIAppSetUp.recipe(for: entry, program: program)
        let runner = self.runner
        do {
            let spec = try RecipeCommand.makeSpec(recipe: recipe, model: "", prompt: prompt, workDirectory: folder,
                                                  timeout: timing.testTimeout)
            let result = try await interruptible(stop) { try await runner.run(spec) }
            if halted(stop) { return nil }
            if result.exitCode == 0, NewBotProbe.isGoodAnswer(result.stdout) { return nil }
            let text = result.stdout + "\n" + result.stderr
            if ToolFailure.isNetworkDrop(text) { return .noInternet }
            if ToolFailure.looksLikeSignInNeeded(text) { return .loginNotFinished }
            return .testFailed(detail: String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        } catch is CancellationError {
            return nil
        } catch ReaderError.timeout {
            return .testFailed(detail: "The test took too long.")
        } catch {
            return .testFailed(detail: String(describing: error))
        }
    }
}

/// The latest QR code a running login printed, and whether the login has ended. Lock-protected.
final class CodeRelay: @unchecked Sendable { // all state is behind `lock`
    private let lock = NSLock()
    private var code: String?
    private var done = false
    var value: String? { lock.withLock { code } }
    var finished: Bool { lock.withLock { done } }
    func set(_ text: String) { lock.withLock { code = text } }
    func finish() { lock.withLock { done = true } }
}
