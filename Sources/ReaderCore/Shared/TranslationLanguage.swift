import Foundation

// SHARED, FROZEN (Stage 4 Step 0). Contract: specs/stage4-interfaces.md. UI and storage: Worker 3.

/// A language to translate into: any language, not only the app's two (IDEAS §4 "Translation language").
public struct TranslationLanguage: Sendable, Hashable, Codable, Identifiable {
    /// BCP-47 code for the common ones ("zh-Hans", "en", "ja"…); for "Other…" the typed name, lowercased.
    public var code: String
    /// Menu label, in the language itself ("日本語").
    public var nativeName: String
    /// How prompts name it ("Japanese").
    public var promptName: String

    public var id: String { code }

    public init(code: String, nativeName: String, promptName: String) {
        self.code = code
        self.nativeName = nativeName
        self.promptName = promptName
    }

    public init(_ app: AppLanguage) {
        self.init(code: app.rawValue, nativeName: app.nativeName, promptName: app.promptName)
    }

    public static let chinese = TranslationLanguage(.chinese)
    public static let english = TranslationLanguage(.english)
    /// The fixed choices in the menus, in order; "Other…" comes after them.
    public static let common: [TranslationLanguage] = [
        .chinese, .english,
        TranslationLanguage(code: "ja", nativeName: "日本語", promptName: "Japanese"),
        TranslationLanguage(code: "ko", nativeName: "한국어", promptName: "Korean"),
        TranslationLanguage(code: "fr", nativeName: "Français", promptName: "French"),
        TranslationLanguage(code: "de", nativeName: "Deutsch", promptName: "German"),
        TranslationLanguage(code: "es", nativeName: "Español", promptName: "Spanish"),
    ]

    /// "Other…": any language name the user types.
    public static func other(named name: String) -> TranslationLanguage {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranslationLanguage(code: trimmed.lowercased(), nativeName: trimmed, promptName: trimmed)
    }

    /// False when `text` is already in this language (shown once, no translation line). Only Chinese and English
    /// can be detected; text in any other language is always translated.
    public func needsTranslation(_ text: String) -> Bool {
        switch Language.detect(text) {
        case .chinese: code != TranslationLanguage.chinese.code
        case .english: code != TranslationLanguage.english.code
        case .other: true
        }
    }
}

/// The saved choice: Automatic, or a fixed language.
public enum TranslationChoice: Sendable, Hashable, Codable {
    case automatic
    case fixed(TranslationLanguage)

    /// Automatic: into the app language, or the other one if `text` is already in it (the old behaviour).
    public func resolve(for text: String, app: AppLanguage = .current) -> TranslationLanguage {
        switch self {
        case .automatic: TranslationLanguage(app.translationTarget(for: text))
        case .fixed(let language): language
        }
    }
}
