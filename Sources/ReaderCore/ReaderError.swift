import Foundation

/// Every failure the sidebar can show, with one line of copy each (U16).
public enum ReaderError: Error, Sendable, Equatable {
    case noModelChosen
    case noAPIKey
    case badAPIKey
    case rateLimited
    case overloaded
    case noNetwork
    case serverNotRunning(ProviderKind)
    case modelNotLoaded(String, ProviderKind)
    case contextTooLong
    case timeout
    case invalidServerAddress
    /// The stream ended at the length limit before any answer text (a thinking model used it all on reasoning).
    case ranOutWhileThinking
    /// No answer text within `ModelRequest.answerDeadline` (a slow local model, usually still thinking).
    case tooSlow(ProviderKind)
    /// The stream ended with no text at all.
    case emptyAnswer
    /// Some answer text arrived, then the length limit hit or the stream stopped without its end marker.
    case cutShort
    /// The key works but this model (or feature) isn't available to it (Claude `permission_error`).
    case noModelAccess
    /// Subscription tools (Claude Code, Codex, Gemini): not found on this Mac / not signed in / plan limit hit /
    /// found but couldn't start (the executable's name).
    /// `name`: the bot's own name for a user-added bot (`.customTool`), when known.
    case toolNotInstalled(ProviderKind, name: String? = nil)
    case toolNotSignedIn(ProviderKind)
    case toolLimitReached(ProviderKind)
    case toolNotLaunchable(String)
    /// A command-line AI app couldn't reach its own server (network drop, VPN): the app's name.
    case toolCouldntReachServer(String)
    /// Box and ask: the box holds no text and the chosen model can't see images.
    case areaNeedsVision
    /// Box and ask: the picture of the box couldn't be made, and the box holds no text.
    case areaNotCaptured
    case other(String)

    public var message: String {
        switch self {
        case .noModelChosen:
            "Choose a model to start."
        case .noAPIKey:
            "No API key yet. Add one in Settings."
        case .badAPIKey:
            "The API key was rejected. Check it in Settings."
        case .rateLimited:
            "Rate limit reached. Wait a moment, then try again."
        case .overloaded:
            "The model is busy right now. Try again in a minute."
        case .noNetwork:
            "No internet connection. Check your network, then try again."
        case .serverNotRunning(let kind):
            "\(kind.displayName) isn't running. Start it, then try again."
        case .modelNotLoaded(let name, let kind):
            kind.isLocal
                ? "Model \u{201C}\(name)\u{201D} isn't loaded. Load it in \(kind.displayName) or pick another in Settings."
                : "Model \u{201C}\(name)\u{201D} isn't available. Pick another in Settings."
        case .contextTooLong:
            "That's too much text for the model. Select less, or lower Characters sent in Settings."
        case .timeout:
            "The model took too long to answer. Try again."
        case .invalidServerAddress:
            "The server address isn't valid."
        case .ranOutWhileThinking:
            "The model ran out of room while thinking. Try again."
        case .tooSlow(let kind):
            kind.isLocal
                ? "The model took too long. A smaller model in \(kind.displayName) answers faster."
                : "The model took too long to answer. Try again."
        case .emptyAnswer:
            "The model returned no text. Try again."
        case .cutShort:
            "Answer was cut short."
        case .noModelAccess:
            "This API key can't use the chosen model. Pick another in Settings."
        case .toolNotInstalled(let kind, let name):
            if kind == .customTool {
                name.map { "\($0) isn't on this Mac anymore." } ?? "This AI app isn't on this Mac anymore."
            } else {
                "\(kind.displayName) isn't installed on this Mac."
            }
        case .toolNotSignedIn(let kind):
            kind.signInHint
        case .toolLimitReached(let kind):
            "\(kind.displayName) usage limit reached. Try again later."
        case .toolNotLaunchable(let name):
            "Couldn't start \(name)."
        case .toolCouldntReachServer(let name):
            "\(name) couldn't reach its server. Check your VPN or internet, then click Try Again."
        case .areaNeedsVision:
            "This model can't see images, and there's no text in the box. Choose a model that sees images in Settings."
        case .areaNotCaptured:
            "Couldn't capture the boxed area. Try again."
        case .other(let detail):
            detail.isEmpty ? "Something went wrong. Try again." : "Something went wrong: \(String(detail.prefix(160)))"
        }
    }

    /// Whether the error line should offer "Open Settings…" next to "Try Again".
    public var suggestsSettings: Bool {
        switch self {
        case .noModelChosen, .noAPIKey, .badAPIKey, .noModelAccess, .modelNotLoaded, .contextTooLong, .invalidServerAddress, .toolNotInstalled, .areaNeedsVision: true
        case .tooSlow(let kind): kind.isLocal
        default: false
        }
    }

    public static func from(urlError: URLError, kind: ProviderKind) -> ReaderError {
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return kind.isLocal ? .serverNotRunning(kind) : .noNetwork
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return kind.isLocal ? .serverNotRunning(kind) : .noNetwork
        default:
            return .other(urlError.localizedDescription)
        }
    }
}
