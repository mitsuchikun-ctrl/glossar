import Foundation
import ReaderCore

// Every UI string in the app goes through `L10n.tr` (SwiftUI's own LocalizedStringKey lookup follows the
// Mac's language, not the app setting). Keys are the English text; the zh-Hans dictionary is in
// L10nZhHans.swift. `scripts/check_l10n.py` (run by build.sh) fails if a key used in code has no entry.

enum L10nZhHans {}

enum L10n {
    /// The string in the app language (follows the Mac; fixed per launch).
    static func tr(_ key: String) -> String {
        switch AppLanguage.current {
        case .chinese: merged[key] ?? key
        case .english: key
        }
    }

    /// Base dictionary plus the per-area tables (`L10nZhHans.settings`, `.answer`, `.window`).
    static let merged: [String: String] = {
        var all = zhHans
        for table in [L10nZhHans.settings, L10nZhHans.answer, L10nZhHans.window, L10nZhHans.prep, L10nZhHans.visuals,
                      L10nZhHans.vision, L10nZhHans.box, L10nZhHans.bilingual, L10nZhHans.speed,
                      L10nZhHans.connect, L10nZhHans.bots, L10nZhHans.language, L10nZhHans.thumbnails,
                      L10nZhHans.formats, L10nZhHans.stage6,
                      L10nZhHans.notes6, L10nZhHans.share6, L10nZhHans.web6, L10nZhHans.partner6, L10nZhHans.answerLanguage,
                      L10nZhHans.sweepB, L10nZhHans.sweepC,
                      L10nZhHans.guide7, L10nZhHans.helper7, L10nZhHans.update7, L10nZhHans.sample7,
                      L10nZhHans.buttons8, L10nZhHans.setUp8,
                      L10nZhHans.v04A, L10nZhHans.v04B, L10nZhHans.v04C] {
            all.merge(table) { _, new in new }
        }
        return all
    }()

    /// `String(format:)` on the translated format, e.g. `L10n.tr("Page %d of %d", page, count)`.
    static func tr(_ key: String, _ args: any CVarArg...) -> String {
        String(format: tr(key), arguments: args)
    }
}

extension ReaderError {
    /// `message` in the app language. UI shows this, never `message`.
    @MainActor var localizedMessage: String {
        switch self {
        case .noModelChosen:
            L10n.tr("Choose a model to start.")
        case .noAPIKey:
            L10n.tr("No API key yet. Add one in Settings.")
        case .badAPIKey:
            L10n.tr("The API key was rejected. Check it in Settings.")
        case .rateLimited:
            L10n.tr("Rate limit reached. Wait a moment, then try again.")
        case .overloaded:
            L10n.tr("The model is busy right now. Try again in a minute.")
        case .noNetwork:
            L10n.tr("No internet connection. Check your network, then try again.")
        case .serverNotRunning(let kind):
            L10n.tr("%@ isn't running. Start it, then try again.", kind.displayName)
        case .modelNotLoaded(let name, let kind):
            kind.isLocal
                ? L10n.tr("Model \u{201C}%@\u{201D} isn't loaded. Load it in %@ or pick another in Settings.", name, kind.displayName)
                : L10n.tr("Model \u{201C}%@\u{201D} isn't available. Pick another in Settings.", name)
        case .contextTooLong:
            L10n.tr("That's too much text for the model. Select less, or lower Characters sent in Settings.")
        case .timeout:
            L10n.tr("The model took too long to answer. Try again.")
        case .ranOutWhileThinking:
            L10n.tr("The model ran out of room while thinking. Try again.")
        case .tooSlow(let kind):
            kind.isLocal
                ? L10n.tr("The model took too long. A smaller model in %@ answers faster.", kind.displayName)
                : L10n.tr("The model took too long to answer. Try again.")
        case .invalidServerAddress:
            L10n.tr("The server address isn't valid.")
        case .emptyAnswer:
            L10n.tr("The model returned no text. Try again.")
        case .cutShort:
            L10n.tr("Answer was cut short.")
        case .noModelAccess:
            L10n.tr("This API key can't use the chosen model. Pick another in Settings.")
        case .toolNotInstalled(let kind, let name):
            if kind == .customTool {
                name.map { L10n.tr("%@ isn't on this Mac anymore.", $0) } ?? L10n.tr("This AI app isn't on this Mac anymore.")
            } else {
                L10n.tr("%@ isn't installed on this Mac.", kind.displayName)
            }
        case .toolNotSignedIn(let kind):
            switch kind {
            case .claudeCode: L10n.tr("Claude Code isn't signed in. Open Terminal and run `claude` once.")
            case .codexCLI: L10n.tr("Codex isn't signed in. Open the ChatGPT app, sign in, then try again.")
            default: L10n.tr("Gemini isn't signed in. Open the Gemini app, sign in, then try again.")
            }
        case .toolLimitReached(let kind):
            L10n.tr("%@ usage limit reached. Try again later.", kind.displayName)
        case .toolNotLaunchable(let name):
            L10n.tr("Couldn't start %@.", name)
        case .toolCouldntReachServer(let name):
            L10n.tr("%@ couldn't reach its server. Check your VPN or internet, then click Try Again.", name)
        case .areaNeedsVision:
            L10n.tr("This model can't see images, and there's no text in the box. Choose a model that sees images in Settings.")
        case .areaNotCaptured:
            L10n.tr("Couldn't capture the boxed area. Try again.")
        case .other(let detail):
            detail.isEmpty
                ? L10n.tr("Something went wrong. Try again.")
                : L10n.tr("Something went wrong: %@", String(detail.prefix(160)))
        }
    }
}
