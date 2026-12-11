import Foundation

// SHARED, FROZEN (Stage 4 Step 0). Contract: specs/stage4-interfaces.md. Implementation: Worker 1.

/// Which API service a key belongs to, from its shape only. Never sends the key anywhere (IDEAS §5 "API").
public enum KeyServiceGuess: Sendable, Equatable {
    case known(ProviderKind)
    /// Look-alike key (e.g. `sk-…`): ask "Which service is this key from?" with these choices.
    case ambiguous([ProviderKind])
    case unknown

    /// Services whose keys are a plain `sk-…` string (most likely first).
    public static let lookAlikeServices: [ProviderKind] = [.openAI, .deepSeek, .qwen, .kimi]

    /// Every API service the menu can offer for a key of unknown shape (no custom server: that is Advanced).
    public static let apiServices: [ProviderKind] = [.claude, .openAI, .gemini, .openRouter, .deepSeek, .qwen, .kimi, .glm, .doubao]

    /// Conservative: a service is named only when its key format is distinctive. Shapes from each vendor's docs.
    public static func guess(apiKey: String) -> KeyServiceGuess {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count >= 16, !key.contains(where: \.isWhitespace) else { return .unknown }
        if key.hasPrefix("sk-ant-") { return .known(.claude) }
        if key.hasPrefix("sk-or-") { return .known(.openRouter) }
        if key.hasPrefix("AIza") { return .known(.gemini) }
        // OpenAI project, service-account and admin keys.
        if key.hasPrefix("sk-proj-") || key.hasPrefix("sk-svcacct-") || key.hasPrefix("sk-admin-") { return .known(.openAI) }
        if key.hasPrefix("sk-") { return .ambiguous(lookAlikeServices) }
        // Volcengine Ark (Doubao): a bare UUID.
        if UUID(uuidString: key) != nil { return .known(.doubao) }
        // Zhipu (GLM): `<32 hex id>.<secret>`.
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 2, parts[0].count == 32, parts[0].allSatisfy(\.isHexDigit),
           parts[1].count >= 8, parts[1].allSatisfy({ $0.isLetter || $0.isNumber }) {
            return .known(.glm)
        }
        return .unknown
    }
}
