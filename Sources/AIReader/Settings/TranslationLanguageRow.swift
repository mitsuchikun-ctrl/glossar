import ReaderCore
import SwiftUI

// SHARED SIGNATURE (Stage 4 Step 0), implementation: Worker 3. Worker 1 places it in Settings.

/// Settings row: `Translate into: Automatic ▾`. Used by Translate, the box bubble and bilingual mode
/// (a document switched in bilingual mode keeps its own choice).
struct TranslationLanguageRow: View {
    @State private var preferences = TranslationPreferences.shared
    @State private var askingOther = false

    private static let automaticTag = ""
    private static let otherTag = "\u{0}other"

    var body: some View {
        Picker(L10n.tr("Default language"), selection: selection) {
            Text(L10n.tr("Automatic")).tag(Self.automaticTag)
            Divider()
            ForEach(languages) { Text($0.nativeName).tag($0.code) }
            Divider()
            Text(L10n.tr("Other\u{2026}")).tag(Self.otherTag)
        }
        .help(L10n.tr("Automatic translates into your Mac\u{2019}s language, or into the other one when the text is already in it."))
        .popover(isPresented: $askingOther, arrowEdge: .bottom) {
            OtherLanguageForm { preferences.defaultChoice = .fixed($0) }
        }
    }

    /// The common languages, plus a typed one that is the current default.
    private var languages: [TranslationLanguage] {
        var list = TranslationLanguage.common
        if case .fixed(let language) = preferences.defaultChoice, !list.contains(where: { $0.code == language.code }) {
            list.append(language)
        }
        return list
    }

    private var selection: Binding<String> {
        Binding {
            if case .fixed(let language) = preferences.defaultChoice { return language.code }
            return Self.automaticTag
        } set: { tag in
            switch tag {
            case Self.automaticTag: preferences.defaultChoice = .automatic
            case Self.otherTag: askingOther = true
            default:
                if let language = languages.first(where: { $0.code == tag }) { preferences.defaultChoice = .fixed(language) }
            }
        }
    }
}

/// "Other…": type any language name. Shared by Settings and the bilingual language button.
struct OtherLanguageForm: View {
    let onDone: (TranslationLanguage) -> Void
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Translate into another language")).font(.headline)
            TextField(L10n.tr("Language, e.g. Italian"), text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit(done)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Use"), action: done)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(14)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func done() {
        guard !trimmed.isEmpty else { return }
        // A typed name that matches a common language uses that one (so "Japanese" or "日本語" isn't stored twice).
        let known = TranslationLanguage.common.first {
            $0.nativeName.caseInsensitiveCompare(trimmed) == .orderedSame || $0.promptName.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        onDone(known ?? .other(named: trimmed))
        dismiss()
    }
}
