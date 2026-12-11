import Foundation
import Observation
import ReaderCore

// SHARED SIGNATURES (Stage 4 Step 0), implementation: Worker 3.

/// The translation language: a Settings default, a per-document choice (set from bilingual mode), recent picks.
/// Stored in UserDefaults as JSON (not in `--demo`, which keeps everything in memory).
@MainActor @Observable
final class TranslationPreferences {
    static let shared = TranslationPreferences()

    /// Settings → Translate into.
    var defaultChoice: TranslationChoice = .automatic {
        didSet { save(defaultChoice, key: Self.defaultKey) }
    }
    /// Most recent first, at most 3.
    private(set) var recent: [TranslationLanguage] = []
    /// Document key → choice. Observed, so the toolbar and menus update when a document's choice changes.
    private var documents: [String: TranslationChoice] = [:]

    private static let defaultKey = "translation.default"
    private static let recentKey = "translation.recent"
    private static func documentKey(_ key: String) -> String { "translation.document.\(key)" }
    @ObservationIgnored private let persists = !LaunchOptions.isDemo
    @ObservationIgnored private let defaults = UserDefaults.standard
    /// Tab chat → its document key, so Translate in the sidebar and the box bubble follow the document's choice.
    @ObservationIgnored private let sessionKeys = NSMapTable<ChatSession, NSString>.weakToStrongObjects()

    private init() {
        if persists {
            defaultChoice = load(TranslationChoice.self, key: Self.defaultKey) ?? .automatic
            recent = load([TranslationLanguage].self, key: Self.recentKey) ?? []
        }
    }

    /// The document's choice, or the default. `documentKey` is the same key bilingual mode uses per document.
    func choice(forDocument documentKey: String?) -> TranslationChoice {
        guard let documentKey else { return defaultChoice }
        if let known = documents[documentKey] { return known }
        guard persists, let saved = load(TranslationChoice.self, key: Self.documentKey(documentKey)) else { return defaultChoice }
        documents[documentKey] = saved
        return saved
    }

    func setChoice(_ choice: TranslationChoice, forDocument documentKey: String?) {
        if case .fixed(let language) = choice { noteUsed(language) }
        guard let documentKey else { return }
        documents[documentKey] = choice
        save(choice, key: Self.documentKey(documentKey))
    }

    /// A language just used in bilingual mode goes to the front of the recent list.
    func noteUsed(_ language: TranslationLanguage) {
        let updated = TranslationRecents.adding(language, to: recent)
        guard updated != recent else { return }
        recent = updated
        save(recent, key: Self.recentKey)
    }

    // MARK: Chat

    /// Set by the bilingual model once the document key is known.
    func register(_ session: ChatSession, documentKey: String) {
        sessionKeys.setObject(documentKey as NSString, forKey: session)
    }

    func documentKey(of session: ChatSession) -> String? {
        sessionKeys.object(forKey: session) as String?
    }

    // MARK: Storage

    private func save(_ value: some Encodable, key: String) {
        guard persists, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
