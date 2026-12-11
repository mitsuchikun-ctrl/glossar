import Foundation

public enum DetectedLanguage: Sendable, Equatable {
    case chinese, english, other
}

public enum Language {
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2A6DF: true
        default: false
        }
    }

    /// Chinese if at least 30% of the letters are Han characters; English if most letters are Latin;
    /// anything else (Japanese kana, Cyrillic, Arabic, digits only...) is "other".
    public static func detect(_ text: String) -> DetectedLanguage {
        var han = 0, latin = 0, otherLetters = 0
        for s in text.unicodeScalars {
            if isCJK(s) { han += 1 }
            else if s.properties.isAlphabetic {
                if s.value < 0x250 { latin += 1 } else { otherLetters += 1 }
            }
        }
        let letters = han + latin + otherLetters
        guard letters > 0 else { return .other }
        if Double(han) / Double(letters) >= 0.3 { return .chinese }
        if Double(latin) / Double(letters) >= 0.5 { return .english }
        return .other
    }

    /// Han characters count one each; other text counts whitespace-separated words.
    public static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for s in text.unicodeScalars {
            if isCJK(s) {
                count += 1
                inWord = false
            } else if s.properties.isWhitespace {
                inWord = false
            } else if !inWord {
                count += 1
                inWord = true
            }
        }
        return count
    }
}
