import Testing
@testable import ReaderCore

@Suite struct AIAppCatalogTests {
    @Test func typedNamesFindTheirApp() {
        #expect(AIAppCatalog.match("Claude Code")?.id == "claude-code")
        #expect(AIAppCatalog.match("豆包")?.id == "doubao-cli")
        #expect(AIAppCatalog.match("doubao")?.kind == .cli)
        #expect(AIAppCatalog.match("DeepSeek")?.kind == .apiOnly)
        #expect(AIAppCatalog.match("Grokk") == nil)
    }

    @Test func chatAppsLeadToTheCompanysCLI() {
        #expect(AIAppCatalog.match("WorkBuddy")?.id == "codebuddy")
        #expect(AIAppCatalog.match("元宝")?.id == "codebuddy")
        #expect(AIAppCatalog.match("ChatGPT")?.id == "codex")
    }

    @Test func everyEntryIsComplete() {
        var ids = Set<String>()
        for e in AIAppCatalog.all {
            #expect(ids.insert(e.id).inserted, "duplicate id \(e.id)")
            switch e.kind {
            case .cli: #expect(e.binary != nil && e.installPage != nil && e.oneShotArguments.contains("{prompt}"))
            case .apiOnly, .local: #expect(e.apiBaseURL != nil)
            case .chatApp: #expect(e.leadsTo.flatMap(AIAppCatalog.entry(id:)) != nil)
            }
        }
    }
}
