import Foundation
import Testing
@testable import ReaderCore

// Stage 4, Worker 3: translation language choice, recent list, live-paragraph parsing.

private func para(_ n: Int, _ text: String, page: Int = 0) -> PageParagraph {
    PageParagraph(id: "p\(page)-\(n)", pageIndex: page, kind: .text, text: text, bounds: .zero, range: nil)
}

private let japanese = TranslationLanguage.common[2]
private let korean = TranslationLanguage.common[3]

@Suite struct TranslationChoiceTests {
    @Test func automaticFollowsTheAppLanguageOrTheOtherOne() {
        #expect(TranslationChoice.automatic.resolve(for: "Battery sales rose in March.", app: .chinese) == .chinese)
        #expect(TranslationChoice.automatic.resolve(for: "三月电池销量上升。", app: .chinese) == .english)
        #expect(TranslationChoice.automatic.resolve(for: "三月电池销量上升。", app: .english) == .english)
    }

    @Test func fixedLanguageIsUsedAsIs() {
        #expect(TranslationChoice.fixed(japanese).resolve(for: "Battery sales rose.", app: .chinese) == japanese)
        let italian = TranslationLanguage.other(named: "  Italian ")
        #expect(italian.code == "italian" && italian.promptName == "Italian")
        #expect(TranslationChoice.fixed(italian).resolve(for: "x") == italian)
    }

    @Test func choiceRoundTripsThroughJSON() throws {
        for choice in [TranslationChoice.automatic, .fixed(japanese), .fixed(.other(named: "Thai"))] {
            let data = try JSONEncoder().encode(choice)
            #expect(try JSONDecoder().decode(TranslationChoice.self, from: data) == choice)
        }
    }

    @Test func sameLanguageParagraphsNeedNoTranslation() {
        #expect(!TranslationLanguage.chinese.needsTranslation("这是中文段落。"))
        #expect(TranslationLanguage.chinese.needsTranslation("This is English."))
        #expect(japanese.needsTranslation("这是中文段落。"))
    }
}

@Suite struct TranslationRecentsTests {
    @Test func mostRecentFirstNoDuplicatesAtMostThree() {
        var recent: [TranslationLanguage] = []
        for language in [TranslationLanguage.chinese, .english, japanese, .english, korean] {
            recent = TranslationRecents.adding(language, to: recent)
        }
        #expect(recent == [korean, .english, japanese])
    }

    @Test func flipGoesBetweenTheTwoMostRecent() {
        let recent = [japanese, TranslationLanguage.chinese]
        #expect(TranslationRecents.flip(from: japanese, recent: recent) == .chinese)
        #expect(TranslationRecents.flip(from: .chinese, recent: recent) == japanese)
        #expect(TranslationRecents.flip(from: korean, recent: recent) == japanese)
        #expect(TranslationRecents.flip(from: japanese, recent: [japanese]) == nil)
    }

    @Test func menuListsRecentThenTheOtherCommonOnes() {
        let lists = TranslationRecents.menu(recent: [japanese, .other(named: "Thai")])
        #expect(lists.recent.map(\.code) == ["ja", "thai"])
        #expect(!lists.common.contains(japanese))
        #expect(lists.common.count == TranslationLanguage.common.count - 1)
    }
}

@Suite struct LiveParagraphParsingTests {
    let paragraphs = [para(0, "One."), para(1, "Two."), para(2, "Three.")]

    @Test func aParagraphIsCompleteOnceTheNextMarkerStarts() {
        #expect(TranslationFormat.completed("[1] 一", for: paragraphs).isEmpty)
        #expect(TranslationFormat.completed("[1] 一\n[2", for: paragraphs).isEmpty)
        #expect(TranslationFormat.completed("[1] 一\n更多\n[2] 二", for: paragraphs) == ["p0-0": "一 更多"])
        #expect(TranslationFormat.completed("[1] 一\n[2] 二\n\n[3]", for: paragraphs) == ["p0-0": "一", "p0-1": "二"])
    }

    @Test func outOfRangeMarkersDoNotCloseAParagraph() {
        #expect(TranslationFormat.completed("[1] 一\n[9] x", for: paragraphs).isEmpty)
    }
}
