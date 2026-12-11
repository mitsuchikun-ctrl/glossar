import Foundation

// SHARED, FROZEN (Stage 2 Step 0). Contract: specs/stage2-interfaces.md §3.

/// The app language (follows the Mac; no setting). Interface, answers and Translate direction follow it.
public enum AppLanguage: String, Sendable, CaseIterable, Identifiable {
    case chinese = "zh-Hans"
    case english = "en"

    public var id: String { rawValue }
    /// lproj / string-catalog language code.
    public var localeIdentifier: String { rawValue }
    /// Picker label, always in its own language.
    public var nativeName: String {
        switch self {
        case .chinese: "中文"
        case .english: "English"
        }
    }
    /// How prompts name it ("Answer in …").
    public var promptName: String {
        switch self {
        case .chinese: "Simplified Chinese"
        case .english: "English"
        }
    }
    public var other: AppLanguage { self == .chinese ? .english : .chinese }

    /// The app language follows the Mac: Chinese if the app's effective preferred language (which honours the
    /// per-app language in System Settings → Language & Region → Applications) starts with "zh", else English.
    /// Fixed for the process lifetime (macOS needs a restart to switch).
    public static let current: AppLanguage = resolve(
        bundleLocalizations: Bundle.main.preferredLocalizations, preferredLanguages: Locale.preferredLanguages)

    public static func resolve(bundleLocalizations: [String], preferredLanguages: [String]) -> AppLanguage {
        let first = bundleLocalizations.first ?? preferredLanguages.first ?? "en"
        return first.lowercased().hasPrefix("zh") ? .chinese : .english
    }

    /// Translate button: into the app language; if the text is already in it, into the other one.
    public func translationTarget(for text: String) -> AppLanguage {
        switch Language.detect(text) {
        case .chinese: self == .chinese ? .english : self
        case .english: self == .english ? .chinese : self
        case .other: self
        }
    }

    /// Bilingual mode: a paragraph already written in this language gets no translation line.
    public func needsTranslation(_ text: String) -> Bool {
        switch Language.detect(text) {
        case .chinese: self != .chinese
        case .english: self != .english
        case .other: true
        }
    }
}
