import CoreGraphics
import Foundation
import Testing
@testable import ReaderCore

@Suite struct PartnerTests {
    func input(kind: RequestKind = .ask, question: String = "What does it mean?", role: PartnerRole = .partner,
               profile: ReaderProfile = ReaderProfile(), local: Bool = false) -> ContextInput {
        var i = ContextInput(title: "Report", headings: ["1. Intro"], nearestHeading: "1. Intro", pageNumber: 1,
                             before: "before text", after: "after text", quote: QuoteRef(selection: "Cell prices fell 20%.", pageIndex: 0),
                             kind: kind, question: question, language: .chinese, rules: local ? .short : .full)
        i.role = role
        i.profile = profile
        i.isLocal = local
        return i
    }

    let profile = ReaderProfile(englishLevel: .intermediate, field: "battery industry analyst", interests: "EV supply chain")

    @Test func defaultRoleAddsNothing() {
        let plain = ContextBuilder(budget: 32_000).build(input()).request.system
        #expect(PartnerRole.partner.promptParagraph == nil)
        #expect(!plain.contains("Role:"))
        #expect(!plain.contains("About the reader"))
    }

    @Test func roleAndProfileGoRightAfterTheRules() {
        let rules = Prompts.system(kind: .ask, language: .chinese, translateTo: .english, rules: .full)
        let system = ContextBuilder(budget: 32_000).build(input(role: .teacher, profile: profile)).request.system
        let expected = rules + "\n\n" + PartnerRole.teacher.promptParagraph! + "\n\n" + profile.promptLine! + "\n\nDocument: Report"
        #expect(system.hasPrefix(expected))
    }

    @Test func builtInRoleTexts() {
        #expect(PartnerRole.teacher.promptParagraph!.contains("English"))
        #expect(PartnerRole.expert.promptParagraph!.contains("questionable"))
        #expect(PartnerRole.translator.promptParagraph!.contains("no extra commentary"))
        for role in PartnerRole.builtIns { #expect(role.isBuiltIn) }
    }

    @Test func customRoleIsOneCappedLine() {
        let role = PartnerRole(name: "Battery\nanalyst", instruction: "Knows CPCA\n\nand CABIA data. " + String(repeating: "x", count: 500))
        let text = role.promptParagraph!
        #expect(!role.isBuiltIn)
        #expect(!text.contains("\n"))
        #expect(text.hasPrefix("Role: Battery analyst. Knows CPCA and CABIA data."))
        #expect(text.count <= "Role: . ".count + PartnerRole.nameCap + PartnerRole.instructionCap)
        #expect(PartnerRole(name: " ", instruction: "").promptParagraph == nil)
    }

    @Test func profileLine() {
        #expect(ReaderProfile().promptLine == nil)
        #expect(ReaderProfile().isEmpty)
        #expect(profile.promptLine == "About the reader: English level: intermediate. Field: battery industry analyst. Interests: EV supply chain.")
        let long = ReaderProfile(englishLevel: .native, field: String(repeating: "f", count: 300), interests: String(repeating: "i", count: 300))
        #expect(long.promptLine!.count <= ReaderProfile.promptCap)
        #expect(ReaderProfile(field: "  ").promptLine == nil)
    }

    @Test func translateIgnoresRoleAndProfile() {
        for local in [false, true] {
            let bare = ContextBuilder(budget: 32_000).build(input(kind: .translate, question: "", local: local)).request
            let withRole = ContextBuilder(budget: 32_000).build(input(kind: .translate, question: "", role: .expert, profile: profile, local: local)).request
            #expect(bare == withRole)
            #expect(!withRole.system.contains("Role:"))
        }
        #expect(ContextBuilder.partnerLines(kind: .translate, role: .teacher, profile: profile).isEmpty)
        #expect(ContextBuilder.partnerLines(kind: .explain, role: .teacher, profile: profile).count == 2)
    }

    @Test func stablePrefixAcrossQuestions() {
        let builder = ContextBuilder(budget: 32_000)
        let a = builder.build(input(question: "First question?", role: .expert, profile: profile)).request
        var second = input(question: "A different question?", role: .expert, profile: profile)
        second.history = [ChatTurn(role: .user, text: "First question?"), ChatTurn(role: .assistant, text: "An answer.")]
        let b = builder.build(second).request
        #expect(a.system == b.system)
        let explain = builder.build(input(kind: .explain, question: "", role: .expert, profile: profile)).request
        #expect(explain.system.contains(PartnerRole.expert.promptParagraph!))
    }

    @Test func rolesRoundTripAsJSON() throws {
        let roles = [PartnerRole(name: "Analyst", instruction: "Compare with last year.")]
        let back = try JSONDecoder().decode([PartnerRole].self, from: JSONEncoder().encode(roles))
        #expect(back == roles)
        let p = try JSONDecoder().decode(ReaderProfile.self, from: JSONEncoder().encode(profile))
        #expect(p == profile)
    }
}

@Suite struct SavedChatTests {
    typealias Item = SavedChatBuilder.Item

    @Test func roundTripKeepsFinishedPairsOnly() throws {
        let q1 = UUID(), a1 = UUID(), q2 = UUID(), a2 = UUID(), q3 = UUID(), a3 = UUID(), q4 = UUID(), a4 = UUID()
        let pageQuote = QuoteRef(selection: "Cell prices fell 20%.", pageIndex: 4)
        let answerQuote = QuoteRef(selection: "fell", answer: a1)
        var area = QuoteRef(area: CGRect(x: 10, y: 20, width: 30, height: 40), pageIndex: 2, thumbnail: Data([1, 2, 3]), innerText: "Figure 3")
        area.wasCut = false
        let items = [
            Item(id: q1, role: .user, text: "Explain", kind: .explain, quote: pageQuote, finished: .done),
            Item(id: a1, role: .assistant, text: "Prices fell [[p.5: Cell prices fell 20%.]]\n<memory>\n- [p.5] prices fell\n</memory>", kind: .explain, quote: nil, finished: .done),
            Item(id: q2, role: .user, text: "Why?", kind: .ask, quote: answerQuote, finished: .done),
            Item(id: a2, role: .assistant, text: "Partial", kind: .ask, quote: nil, finished: .stopped),
            Item(id: q3, role: .user, text: "Failed one", kind: .ask, quote: nil, finished: .done),
            Item(id: a3, role: .assistant, text: "half", kind: .ask, quote: nil, finished: nil),
            Item(id: q4, role: .user, text: "Box", kind: .ask, quote: area, finished: .done),
            Item(id: a4, role: .assistant, text: "", kind: .ask, quote: nil, finished: .stopped),
        ]
        let chat = SavedChatBuilder.build(items)
        #expect(chat.messages.map(\.id) == [q1, a1, q2, a2])
        #expect(chat.messages[1].text == "Prices fell [[p.5: Cell prices fell 20%.]]") // memory stays RAM-only
        #expect(chat.messages[3].state == .stopped)

        let data = try chat.encoded()
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("<memory>"))
        let back = try #require(SavedChat.decode(data))
        #expect(back == chat)
        #expect(back.messages[0].quote?.quoteRef == pageQuote)
        #expect(back.messages[2].quote?.quoteRef.source == .answer(a1))
        #expect(back.messages[0].kind == .explain && back.messages[1].role == .assistant)
    }

    @Test func areaQuoteKeepsBoxButNoPicture() throws {
        let area = QuoteRef(area: CGRect(x: 10, y: 20, width: 30, height: 40), pageIndex: 2, thumbnail: Data([1, 2, 3]), innerText: "Figure 3")
        let saved = SavedQuote(area)
        let json = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        #expect(!json.contains("AQID")) // base64 of the thumbnail
        let ref = saved.quoteRef
        guard case .area(let page, let rect, let png, let inner) = ref.source else { Issue.record("not an area"); return }
        #expect(page == 2 && rect == CGRect(x: 10, y: 20, width: 30, height: 40) && png.isEmpty && inner == "Figure 3")
    }

    @Test func badOrNewerFilesAreIgnored() throws {
        #expect(SavedChat.decode(Data("nope".utf8)) == nil)
        var chat = SavedChat(messages: [])
        chat.version = SavedChat.currentVersion + 1
        #expect(SavedChat.decode(try chat.encoded()) == nil)
        let unknownKind = #"{"version":1,"messages":[{"id":"\#(UUID().uuidString)","role":"user","text":"x","kind":"quiz","state":"done"}]}"#
        #expect(SavedChat.decode(Data(unknownKind.utf8)) == nil)
    }

    @Test func fileNameIsSafe() {
        #expect(SavedChat.fileName(forKey: "ab12") == "ab12.json")
        #expect(SavedChat.fileName(forKey: "../x") == "___x.json")
    }

    @Test func capKeepsNewestAndStartsWithAQuestion() {
        var items: [Item] = []
        for n in 0..<150 {
            items.append(Item(id: UUID(), role: .user, text: "q\(n)", kind: .ask, quote: nil, finished: .done))
            items.append(Item(id: UUID(), role: .assistant, text: "a\(n)", kind: .ask, quote: nil, finished: .done))
        }
        let chat = SavedChatBuilder.build(items)
        #expect(chat.messages.count == SavedChat.messageCap)
        #expect(chat.messages.first?.role == .user)
        #expect(chat.messages.last?.text == "a149")
    }

    @Test func roleTagIsSavedWithoutInstructionAndOldFilesLoad() throws {
        let u = UUID(), a = UUID()
        var answer = Item(id: a, role: .assistant, text: "Answer", kind: .ask, quote: nil, finished: .done)
        answer.partnerRole = PartnerRole(id: "custom", name: "Battery analyst", instruction: "secret instruction")
        let chat = SavedChatBuilder.build([Item(id: u, role: .user, text: "Q", kind: .ask, quote: nil, finished: nil), answer])
        let back = try #require(SavedChat.decode(try chat.encoded()))
        #expect(back.messages.last?.partnerRole?.name == "Battery analyst")
        #expect(back.messages.last?.partnerRole?.instruction == "")
        #expect(back.messages.first?.partnerRole == nil)
        let old = #"{"version":1,"messages":[{"id":"\#(u.uuidString)","role":"user","text":"Q","kind":"ask","state":"done"}]}"#
        #expect(SavedChat.decode(Data(old.utf8))?.messages.first?.partnerRole == nil)
    }
}
