import Foundation

// Stage 6, Worker 4: reading-partner roles and the user's profile (IDEAS.md §4b). Both go into the STABLE part of
// the system prompt (right after the rules), so switching rarely keeps local prefix caching intact.

/// A reading-partner role. The default, `partner`, adds no text (the behaviour before roles existed).
public struct PartnerRole: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Custom roles: the one instruction line the user wrote. Built-ins: empty (their text is `promptParagraph`).
    public var instruction: String

    public init(id: String = UUID().uuidString, name: String, instruction: String) {
        self.id = id
        self.name = name
        self.instruction = instruction
    }

    /// Longest custom name / instruction kept.
    public static let nameCap = 40
    public static let instructionCap = 300

    public static let partner = PartnerRole(id: "partner", name: "Partner", instruction: "")
    public static let teacher = PartnerRole(id: "teacher", name: "Teacher", instruction: "")
    public static let expert = PartnerRole(id: "expert", name: "Expert", instruction: "")
    public static let translator = PartnerRole(id: "translator", name: "Translator", instruction: "")
    public static let builtIns: [PartnerRole] = [.partner, .teacher, .expert, .translator]

    public var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }

    /// One short paragraph for the system prompt, or nil for the default role (nothing added).
    public var promptParagraph: String? {
        switch id {
        case Self.partner.id:
            return nil
        case Self.teacher.id:
            return "Role: a patient teacher. Explain in simple words with one short example, and when it helps end with " +
                "one short question that checks understanding. Point out useful English words, phrases or grammar in the passage."
        case Self.expert.id:
            return "Role: an industry analyst. Add background the document does not give (marked as outside knowledge), " +
                "flag numbers or claims that look questionable, and compare with what is generally known."
        case Self.translator.id:
            return "Role: a translator. Be fast and faithful; give translations and short direct answers with no extra commentary."
        default:
            let name = Self.oneLine(name, cap: Self.nameCap)
            let line = Self.oneLine(instruction, cap: Self.instructionCap)
            if name.isEmpty && line.isEmpty { return nil }
            if line.isEmpty { return "Role: \(name)." }
            return name.isEmpty ? "Role: \(line)" : "Role: \(name). \(line)"
        }
    }

    /// Collapses whitespace and newlines (one stable line) and caps the length.
    public static func oneLine(_ text: String, cap: Int) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return flat.count > cap ? String(flat.prefix(cap)) : flat
    }
}

/// Settings → General → About You. One short line in the system prompt when anything is filled in.
public struct ReaderProfile: Codable, Sendable, Equatable {
    public enum EnglishLevel: String, Codable, Sendable, CaseIterable {
        case notSet, beginner, intermediate, advanced, native
    }

    public var englishLevel: EnglishLevel
    public var field: String
    public var interests: String

    public init(englishLevel: EnglishLevel = .notSet, field: String = "", interests: String = "") {
        self.englishLevel = englishLevel
        self.field = field
        self.interests = interests
    }

    /// Longest profile line sent (characters).
    public static let promptCap = 200

    public var isEmpty: Bool { promptLine == nil }

    /// "About the reader: English level: intermediate. Field: …. Interests: …." at most `promptCap` characters.
    public var promptLine: String? {
        var parts: [String] = []
        if englishLevel != .notSet { parts.append("English level: \(englishLevel.rawValue).") }
        let f = PartnerRole.oneLine(field, cap: 80)
        if !f.isEmpty { parts.append("Field: \(f).") }
        let i = PartnerRole.oneLine(interests, cap: 80)
        if !i.isEmpty { parts.append("Interests: \(i).") }
        guard !parts.isEmpty else { return nil }
        let line = "About the reader: " + parts.joined(separator: " ")
        return line.count > Self.promptCap ? String(line.prefix(Self.promptCap - 1)) + "…" : line
    }
}
