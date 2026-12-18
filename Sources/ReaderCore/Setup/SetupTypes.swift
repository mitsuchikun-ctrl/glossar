import Foundation

// Plain data for the "Set up AI" helper. No UI text here: the app maps these values to L10n.tr literals,
// so every user-visible string stays checkable by scripts/check_l10n.py. Nothing in this file runs anything.

// MARK: AI plans

/// An AI plan the user pays for, as people know it (not the tool's name). The helper asks
/// "Which AI plan do you pay for?" and Glossar maps the plan to the tool that uses it.
public enum AIPlan: String, CaseIterable, Sendable, Codable, Hashable {
    case chatGPT, claude, gemini, grok, doubao

    /// Brand name shown only in the helper's plan step (U20). Not translated.
    public var displayName: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .doubao: "Doubao"
        }
    }

    /// The built-in tool that uses this plan; nil while no tool is hand-checked (Grok).
    public var tool: SubscriptionTool? {
        switch self {
        case .chatGPT: .codex
        case .claude: .claudeCode
        case .gemini: .gemini
        case .grok, .doubao: nil // Doubao runs as a catalog recipe (AIAppCatalog "doubao-cli"), not a built-in tool
        }
    }
}

// MARK: How a plan is connected (data only; PlanConnector carries it out)

/// How the tool gets onto this Mac. Every method is the vendor's official one.
public enum InstallMethod: Sendable, Equatable {
    /// The vendor's own install script, fetched and run by the system shell, e.g. Claude Code's native installer.
    case officialScript(url: URL)
    /// The tool ships inside a Mac app the user downloads from the vendor's page (e.g. Codex in ChatGPT.app).
    case macApp(appName: String, downloadPage: URL)
    /// An npm package, installed with the user's npm (`npm install -g <package>`).
    case npmPackage(name: String)
    /// No hand-checked way yet.
    case notAvailable
}

/// How the user logs in with the plan's account. Login always happens in the browser or the vendor's own app.
public enum LoginMethod: Sendable, Equatable {
    /// Run the tool with these arguments; it opens the plan's normal login page in the browser and waits.
    case toolCommand(arguments: [String])
    /// Log in inside the vendor's Mac app (the tool reuses that login).
    case insideApp(appName: String)
    case notAvailable
}

/// Everything needed to connect one plan, as data. `PlanConnectDescription.make(for:)` gives them (the Connect engine fills in
/// the hand-checked values).
public struct PlanConnectDescription: Sendable, Equatable {
    public var plan: AIPlan
    public var tool: SubscriptionTool?
    public var install: InstallMethod
    public var login: LoginMethod
    /// The plan's normal login page, for "Open the login page again".
    public var loginPage: URL?
    /// The quiet test question; the answer must contain "OK".
    public var testPrompt: String

    public init(plan: AIPlan, tool: SubscriptionTool?, install: InstallMethod, login: LoginMethod,
                loginPage: URL?, testPrompt: String = "Reply with OK") {
        self.plan = plan
        self.tool = tool
        self.install = install
        self.login = login
        self.loginPage = loginPage
        self.testPrompt = testPrompt
    }
}

// MARK: Connect progress

/// One step of Connect, in order. The helper shows one plain line per step (the guide maps them).
public enum ConnectStep: Sendable, Equatable {
    /// Looking at what is already on this Mac.
    case checking
    /// Installing the free add-on; fraction 0…1 when known.
    case installing(fraction: Double?)
    /// The login page is open in the browser; waiting for the user.
    case waitingForLogin
    /// Asking "Reply with OK" quietly.
    case testing
    /// Done: the recipe id to use (`SubscriptionTool.recipeID`).
    case ready(recipeID: String)
    case failed(ConnectFailure)
}

/// Why Connect stopped. Each maps to one line saying what to do, with Try Again.
public enum ConnectFailure: Sendable, Equatable {
    case planNotSupported
    case installFailed(detail: String)
    /// The user closed the macOS password window.
    case installCancelled
    case loginNotFinished
    case testFailed(detail: String)
    case noInternet
    case notEnoughDisk(neededGB: Int)
}

/// One event of the Connect stream.
public struct ConnectProgress: Sendable, Equatable {
    public var plan: AIPlan
    public var step: ConnectStep
    /// Extra detail on some events (Gemini progress, timed out, stopped); nil on ordinary steps.
    public var milestone: ConnectMilestone?

    public init(plan: AIPlan, step: ConnectStep) {
        self.plan = plan
        self.step = step
        self.milestone = nil
    }
}

// MARK: Running commands (fakeable)

/// What a finished command returned.
public struct CommandResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Everything the connect engine does to the Mac goes through this, so tests use fakes and install nothing.
public protocol CommandRunner: Sendable {
    /// Runs to the end (or until `spec.timeout`) and returns the collected output. Never through a shell
    /// unless `spec.executable` is the shell itself (official install scripts only).
    func run(_ spec: SubprocessSpec) async throws -> CommandResult
    /// Opens a web page in the user's browser.
    func openInBrowser(_ url: URL) async throws
    /// Like `run`, but each output line is handed over as it arrives (a sign-in's QR code must show at once).
    /// The default runs to the end, then delivers the lines.
    func runStreaming(_ spec: SubprocessSpec, onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult
    func isExecutable(_ path: String) -> Bool
    func fileExists(_ path: String) -> Bool
}

extension CommandRunner {
    public func runStreaming(_ spec: SubprocessSpec, onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
        let result = try await run(spec)
        result.stdout.split(separator: "\n", omittingEmptySubsequences: false).forEach { onLine(String($0)) }
        return result
    }
}

/// Connects a plan: install if needed → login in the browser → quiet test. Events end with `.ready` or `.failed`.
public protocol PlanConnecting: Sendable {
    func connect(_ plan: AIPlan) -> AsyncStream<ConnectProgress>
}

// MARK: Is this Mac strong enough for a local model?

/// What this Mac has, read without asking the user.
public struct MacCapability: Sendable, Equatable {
    /// e.g. "Apple M5"; empty when unknown.
    public var chipName: String
    public var memoryGB: Int
    public var freeDiskGB: Int

    public init(chipName: String, memoryGB: Int, freeDiskGB: Int) {
        self.chipName = chipName
        self.memoryGB = memoryGB
        self.freeDiskGB = freeDiskGB
    }
}

/// The local-model verdict. The app turns `tier` into a plain sentence; `suggestedSize` is a model size
/// label such as "4–8B" (not translated).
public struct LocalModelAdvice: Sendable, Equatable {
    public enum Tier: Sendable, Equatable, CaseIterable {
        /// Under 16 GB: an AI plan is a better fit.
        case tooSlow
        /// 16 GB: small models (~4–8B).
        case small
        /// 24–32 GB: ~9B fast, 27B works but slow.
        case good
        /// 64 GB and more: larger models.
        case great
    }

    public var tier: Tier
    public var suggestedSize: String
    /// Disk the suggested model needs.
    public var diskNeededGB: Int
    /// True when `MacCapability.freeDiskGB` is below `diskNeededGB`.
    public var diskIsShort: Bool

    public init(tier: Tier, suggestedSize: String, diskNeededGB: Int, diskIsShort: Bool) {
        self.tier = tier
        self.suggestedSize = suggestedSize
        self.diskNeededGB = diskNeededGB
        self.diskIsShort = diskIsShort
    }
}
