import Foundation
import Testing
@testable import ReaderCore

@Suite struct BoxAskTests {
    private func areaInput(kind: RequestKind, question: String = "", text: String = "") -> ContextInput {
        var input = ContextInput(kind: kind, language: .english, rules: .full)
        input.question = question
        input.quote = QuoteRef(area: CGRect(x: 0, y: 0, width: 100, height: 50), pageIndex: 2, thumbnail: Data(), innerText: text)
        return input
    }

    @Test func areaWithoutQuestionUsesAreaWording() {
        let explain = ContextBuilder(budget: 20_000).build(areaInput(kind: .explain, text: "Revenue"))
        #expect(explain.request.turns.last?.text.hasSuffix("Explain what is in the boxed area.") == true)
        let translate = ContextBuilder(budget: 20_000).build(areaInput(kind: .translate))
        #expect(translate.request.turns.last?.text.hasSuffix("Translate the text in the boxed area (read it from the picture if needed).") == true)
        let typed = ContextBuilder(budget: 20_000).build(areaInput(kind: .ask, question: "What is the trend?"))
        #expect(typed.request.turns.last?.text.hasSuffix("What is the trend?") == true)
    }

    @Test func textQuotesKeepTheOldWording() {
        var input = ContextInput(kind: .explain, language: .english, rules: .full)
        input.quote = QuoteRef(selection: "Hello", pageIndex: 0)
        let built = ContextBuilder(budget: 20_000).build(input)
        #expect(built.request.turns.last?.text.hasSuffix("Explain the passage.") == true)
    }

    @Test func noTextAndNoVisionErrorSuggestsSettings() {
        let error = ReaderError.areaNeedsVision
        #expect(error.suggestsSettings)
        #expect(error.message == "This model can't see images, and there's no text in the box. Choose a model that sees images in Settings.")
        #expect(!ReaderError.areaNotCaptured.suggestsSettings)
    }

    @Test func imageFitShrinksUntilUnderTheLimit() {
        var sides: [Int] = []
        // Fake renderer: size grows with the square of the long side.
        let result = AreaImageFit.fit(startSide: 1568, maxBytes: 1_000_000) { side in
            sides.append(side)
            return (Data(count: side * side), side, side)
        }
        #expect(result != nil)
        #expect(result!.png.count <= 1_000_000)
        #expect(sides.count > 1 && sides.count <= 4)
        #expect(sides == sides.sorted(by: >))
    }

    @Test func imageFitKeepsAnImageThatAlreadyFits() {
        var calls = 0
        let result = AreaImageFit.fit(startSide: 1568) { side in calls += 1; return (Data(count: 1000), side, side) }
        #expect(calls == 1 && result?.width == 1568)
        #expect(AreaImageFit.fit(startSide: 1568, render: { _ in nil }) == nil)
    }

    @Test func staleWorkDirectoriesAreSwept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("AIReader-old"), fresh = root.appendingPathComponent("AIReader-fresh")
        let other = root.appendingPathComponent("Other-old")
        for d in [old, fresh, other] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7_200)], ofItemAtPath: old.path)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7_200)], ofItemAtPath: other.path)
        SubscriptionProvider.sweepStaleWorkDirectories(in: root)
        #expect(!fm.fileExists(atPath: old.path))
        #expect(fm.fileExists(atPath: fresh.path))
        #expect(fm.fileExists(atPath: other.path))
    }
}
