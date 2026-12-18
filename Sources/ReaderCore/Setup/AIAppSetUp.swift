import Foundation

// "Set Up" for a name the user typed, driven by `AIAppCatalog` (one way per case, IDEAS v0.4):
// a known command-line app is found on this Mac, asked "Reply with OK", signed in by Glossar when it needs an
// account, and saved as a recipe; an app that isn't installed gets its official install page; an API-only service
// gets API settings. Pure logic with injected effects, so tests never start a real program.

public enum AIAppSetUp {
    /// What one typed name leads to.
    public enum Route: Sendable, Equatable {
        /// Has an official command-line version.
        case cli(AIAppEntry)
        /// Works with an API key only.
        case apiOnly(AIAppEntry)
        /// Not in the list (or runs locally, which has its own path): Glossar looks for a program of that name.
        case unknown(String)
    }

    public static func route(for typed: String) -> Route {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entry = AIAppCatalog.match(name) else { return .unknown(name) }
        switch entry.kind {
        case .cli: return .cli(entry)
        case .apiOnly: return .apiOnly(entry)
        case .chatApp, .local: return .unknown(name)
        }
    }

    /// [Open official guide]: the entry's install page, or a web search for "<name> official CLI install".
    public static func guideURL(for route: Route) -> URL? {
        switch route {
        case .cli(let entry): return entry.installPage ?? searchURL(name: entry.displayName)
        case .unknown(let name): return searchURL(name: name)
        case .apiOnly: return nil
        }
    }

    public static func searchURL(name: String) -> URL? {
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: "\(name) official CLI install")]
        return parts?.url
    }

    // MARK: Recipe

    /// The arguments for one question. Doubao runs in an empty work folder and asks before it does anything
    /// (never `always_allow`, never `--dangerously-bypass…`); every other app uses the list's own arguments.
    public static func arguments(for entry: AIAppEntry) -> [String] {
        if entry.id == "doubao-cli" { return ["-C", "{folder}", "--permission-mode", "ask_always", "-p", "{prompt}"] }
        return entry.oneShotArguments
    }

    /// The recipe for a catalog app whose program is at `program` (enabled; saved only when the user clicks Use).
    public static func recipe(for entry: AIAppEntry, program: String) -> ToolRecipe {
        ToolRecipe(id: entry.id, name: entry.displayName, program: program, arguments: arguments(for: entry),
                   input: .argument, output: .text, textField: nil, models: [], enabled: true, source: .manual)
    }

    /// The program on this Mac (safe, executable), or nil.
    public static func locateProgram(_ entry: AIAppEntry,
                                     home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                     path: String? = ProcessInfo.processInfo.environment["PATH"],
                                     isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        guard let binary = entry.binary else { return nil }
        return NewBotProbe.locate(binary, home: home, path: path, isExecutable: isExecutable)
    }

    // MARK: Run

    public enum Progress: Sendable, Equatable {
        case testing
        /// Glossar started the app's sign-in. `code`: a QR code the app printed, as monospaced text.
        case signingIn(code: String?)
    }

    public enum TestResult: Sendable, Equatable {
        case answered
        case failed(ReaderError)
    }

    public enum Outcome: Sendable, Equatable {
        case works(ToolRecipe)
        /// No program of that name on this Mac.
        case notInstalled
        /// It is here but didn't answer (after signing in, when it has a sign-in).
        case noWay(ReaderError?)
    }

    /// Finds the app, asks "Reply with OK" through `test`; when that fails and the app has a sign-in, starts it
    /// (Glossar runs the app's own login; the user only finishes it in the browser or with their phone), then asks
    /// again. A dropped connection is not a sign-in problem: it ends here with that error.
    public static func run(
        entry: AIAppEntry, runner: any CommandRunner,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        path: String? = ProcessInfo.processInfo.environment["PATH"],
        signInTimeout: TimeInterval = 300,
        progress: @escaping @Sendable (Progress) -> Void,
        test: @Sendable (ToolRecipe) async -> TestResult
    ) async -> Outcome {
        guard let program = locateProgram(entry, home: home, path: path, isExecutable: runner.isExecutable) else {
            return .notInstalled
        }
        let recipe = recipe(for: entry, program: program)
        progress(.testing)
        var result = await test(recipe)
        if result == .answered { return .works(recipe) }
        if case .failed(let error) = result, case .toolCouldntReachServer = error { return .noWay(error) }
        guard entry.signIn != .none else {
            if case .failed(let error) = result { return .noWay(error) }
            return .noWay(nil)
        }
        if Task.isCancelled { return .noWay(nil) }
        progress(.signingIn(code: nil))
        _ = await AIAppSignIn.start(entry: entry, program: program, runner: runner, timeout: signInTimeout) { code in
            progress(.signingIn(code: code))
        }
        if Task.isCancelled { return .noWay(nil) }
        progress(.testing)
        result = await test(recipe)
        if result == .answered { return .works(recipe) }
        if case .failed(let error) = result { return .noWay(error) }
        return .noWay(nil)
    }

    /// The real test: the same `RecipeProvider` the app uses, asking "Reply with OK".
    public static func liveTest(launcher: any SubprocessLauncher = ProcessRunner(),
                                timeout: TimeInterval = 30) -> @Sendable (ToolRecipe) async -> TestResult {
        { recipe in
            let provider = RecipeProvider(recipe: recipe, model: "", launcher: launcher, timeout: timeout)
            var reply = ""
            do {
                for try await event in provider.stream(ToolRecipeRunner.testRequest) {
                    if case .text(let text) = event { reply += text }
                    if reply.count > 300 { break }
                }
            } catch let error as ReaderError {
                return .failed(error)
            } catch {
                return .failed(.other(""))
            }
            return NewBotProbe.isGoodAnswer(reply) ? .answered : .failed(.emptyAnswer)
        }
    }
}

// MARK: - Sign-in

/// Starts an app's own sign-in from `AIAppEntry.signIn`. The user never types a command.
public enum AIAppSignIn {
    /// Runs the sign-in and waits until it ends (or `timeout`). `.browser`: the app opens the browser itself.
    /// `.qrCode`: the QR code the app prints is handed to `onCode` as text (monospaced), or a printed web address is
    /// opened. `.page`: the vendor's page is opened and nothing is waited for. True when the sign-in command
    /// ended normally.
    public static func start(entry: AIAppEntry, program: String, runner: any CommandRunner, timeout: TimeInterval = 300,
                             onCode: @escaping @Sendable (String) -> Void) async -> Bool {
        switch entry.signIn {
        case .none:
            return true
        case .page(let url):
            try? await runner.openInBrowser(url)
            // Nothing to wait on: give the user a moment to sign in before the next check.
            try? await Task.sleep(for: .seconds(min(timeout, 20)))
            return true
        case .browser(let arguments):
            guard !arguments.isEmpty else { return true } // the app's first question runs its own sign-in
            return await runLogin(program: program, arguments: arguments, runner: runner, timeout: timeout,
                                  watchOutput: false, onCode: onCode)
        case .qrCode(let arguments):
            return await runLogin(program: program, arguments: arguments, runner: runner, timeout: timeout,
                                  watchOutput: true, onCode: onCode)
        }
    }

    private static func runLogin(program: String, arguments: [String], runner: any CommandRunner, timeout: TimeInterval,
                                 watchOutput: Bool, onCode: @escaping @Sendable (String) -> Void) async -> Bool {
        let spec = SubprocessSpec(executable: URL(fileURLWithPath: program), arguments: arguments,
                                  workingDirectory: FileManager.default.temporaryDirectory, timeout: timeout)
        let watcher = TerminalOutputWatcher(runner: runner, onCode: onCode)
        do {
            let result = try await runner.runStreaming(spec) { line in if watchOutput { watcher.feed(line) } }
            return result.exitCode == 0
        } catch {
            return false
        }
    }
}

/// Reads a sign-in's output as it arrives: collects the QR code (lines of block characters) and opens a printed
/// web address once. Lock-protected; fed from the runner's threads.
final class TerminalOutputWatcher: @unchecked Sendable { // all state is behind `lock`
    private let lock = NSLock()
    private let runner: any CommandRunner
    private let onCode: @Sendable (String) -> Void
    private var lines: [String] = []
    private var lastCode = ""
    private var openedURL = false

    init(runner: any CommandRunner, onCode: @escaping @Sendable (String) -> Void) {
        self.runner = runner
        self.onCode = onCode
    }

    func feed(_ line: String) {
        let (code, url): (String?, URL?) = lock.withLock {
            lines.append(line)
            let block = TerminalQR.block(from: lines)
            let newCode = block != nil && block != lastCode ? block : nil
            if let block { lastCode = block }
            var toOpen: URL?
            if block == nil, !openedURL, let found = TerminalQR.webAddress(in: line) { openedURL = true; toOpen = found }
            return (newCode, toOpen)
        }
        if let code { onCode(code) }
        if let url { Task { try? await runner.openInBrowser(url) } }
    }
}

/// Finds a QR code printed with block characters in a program's output.
public enum TerminalQR {
    static let blocks: Set<Character> = ["█", "▀", "▄", "▌", "▐", "▓", "▒", "░", "■", "□"]

    /// A line of a QR drawing: made (almost) only of block characters and spaces, with enough blocks.
    static func isQRLine(_ line: String) -> Bool {
        let chars = line.filter { !$0.isWhitespace }
        guard chars.count >= 10 else { return false }
        return chars.filter { blocks.contains($0) }.count * 10 >= chars.count * 9
    }

    /// The longest run of consecutive QR lines (at least 8), as one text, trailing spaces trimmed.
    public static func block(from lines: [String]) -> String? {
        var best: [String] = [], run: [String] = []
        for line in lines {
            if isQRLine(line) { run.append(line) } else { if run.count > best.count { best = run }; run = [] }
        }
        if run.count > best.count { best = run }
        guard best.count >= 8 else { return nil }
        return best.map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n")
    }

    /// The first https web address in a line that isn't on this Mac.
    public static func webAddress(in line: String) -> URL? {
        guard let range = line.range(of: "https://[^\\s\"'<>)]+", options: .regularExpression),
              let url = URL(string: String(line[range])), let host = url.host,
              !["localhost", "127.0.0.1", "::1"].contains(host) else { return nil }
        return url
    }
}

// MARK: - Node.js

/// Where Node.js (which the Doubao command-line app needs) may already be on this Mac.
public enum NodeLocator {
    /// The `bin` folders of nvm's installed versions, newest first.
    public static func nvmBinFolders(home: URL, list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [String] {
        let root = home.appendingPathComponent(".nvm/versions/node").path
        return list(root).filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(root)/\($0)/bin" }
    }

    /// Usual places for `node`, in order.
    public static func candidates(home: URL, list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [String] {
        let h = home.path
        return ["/opt/homebrew/bin/node", "/usr/local/bin/node"] + nvmBinFolders(home: home, list: list).map { "\($0)/node" }
            + ["\(h)/.volta/bin/node", "\(h)/.local/bin/node"]
    }

    public static func find(home: URL, isExecutable: (String) -> Bool,
                            list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> String? {
        candidates(home: home, list: list).first(where: isExecutable)
    }

    /// Major version from `node --version` output ("v22.11.0" → 22).
    public static func majorVersion(_ output: String) -> Int? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "v" }
        return Int(trimmed.prefix { $0.isNumber })
    }

    /// The newest long-term-support release in nodejs.org's `index.json`, e.g. "v22.11.0".
    public static func latestLTS(indexJSON: String) -> String? {
        guard let data = indexJSON.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.first { ($0["lts"] as? String) != nil }?["version"] as? String
    }

    /// nodejs.org's own macOS installer for a version.
    public static func pkgURL(version: String) -> URL? {
        guard version.range(of: "^v[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://nodejs.org/dist/\(version)/node-\(version).pkg")
    }

    /// `pkgutil --check-signature` output of the downloaded installer is accepted when macOS trusts the signature
    /// and it is the OpenJS (Node.js) Foundation's.
    public static func isOfficialSignature(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("signed by a developer id certificate")
            || text.contains("signed by a certificate trusted by macos")
            ? (text.contains("openjs foundation") || text.contains("node.js foundation") || text.contains("hx7739g8fx"))
            : false
    }
}
