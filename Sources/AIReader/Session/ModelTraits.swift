import Foundation

// SHARED (Stage 2 round 1 fixes). Owner: main session. Workers read/call; do not edit.
// Remembers per model whether it has been seen thinking (reasoning before answering),
// and whether the one-time "this model thinks" tip was already shown.
@MainActor
enum ModelTraits {
    private static let thinksKey = "modelTraits.thinks"
    private static let tipShownKey = "modelTraits.thinkTipShown"
    private static let noThinkKey = "modelTraits.seenWithoutThinking"

    /// Record that `model` streamed reasoning before its answer.
    static func noteThinking(_ model: String) { insert(model, into: thinksKey) }
    /// Record that `model` answered without any reasoning.
    static func noteAnsweredWithoutThinking(_ model: String) { insert(model, into: noThinkKey) }

    static func thinks(_ model: String) -> Bool { set(thinksKey).contains(model) }
    static func seenWithoutThinking(_ model: String) -> Bool { set(noThinkKey).contains(model) }

    static func thinkTipShown(_ model: String) -> Bool { set(tipShownKey).contains(model) }
    static func markThinkTipShown(_ model: String) { insert(model, into: tipShownKey) }

    private static func set(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }
    private static func insert(_ model: String, into key: String) {
        guard !model.isEmpty else { return }
        var s = set(key)
        guard s.insert(model).inserted else { return }
        UserDefaults.standard.set(Array(s).sorted(), forKey: key)
    }
}
