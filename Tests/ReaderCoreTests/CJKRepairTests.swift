import CoreText
import Foundation
import PDFKit
import Testing
@testable import ReaderCore

@Suite struct CJKRadicalMappingTests {
    /// Every Kangxi radical (U+2F00–U+2FD5) maps to a unified ideograph.
    @Test func everyKangxiRadicalMaps() {
        for value in UInt32(0x2F00)...0x2FD5 {
            let mapped = PDFToUnicodeRepair.ideograph(for: value)
            #expect(mapped != nil, "U+\(String(value, radix: 16))")
            if let mapped { #expect((0x3400...0x9FFF).contains(mapped)) }
        }
        #expect(PDFToUnicodeRepair.ideograph(for: 0x2F00) == 0x4E00)  // ⼀ → 一
        #expect(PDFToUnicodeRepair.ideograph(for: 0x2F42) == 0x6587)  // ⽂ → 文
        #expect(PDFToUnicodeRepair.ideograph(for: 0x2FD6) == nil)     // unassigned
    }

    @Test func supplementSimplifiedForms() {
        let pairs: [(UInt32, Character)] = [
            (0x2ECB, "车"), (0x2EC5, "见"), (0x2ED3, "长"), (0x2ED4, "门"), (0x2EE2, "马"), (0x2EE9, "黄"),
            (0x2EEC, "齐"), (0x2EEE, "齿"), (0x2EF0, "龙"), (0x2EC6, "角"), (0x2EDD, "食"), (0x2EE7, "卤"),
            (0x2EE8, "麦"), (0x2EDC, "飞"), (0x2EDB, "风"), (0x2EC9, "贝"), (0x2EE5, "鱼"), (0x2EE6, "鸟"),
            (0x2EF3, "龟"), (0x2E9F, "母"), (0x2EDA, "页"),
        ]
        for (radical, ideograph) in pairs {
            #expect(PDFToUnicodeRepair.ideograph(for: radical) == ideograph.unicodeScalars.first?.value,
                    "U+\(String(radical, radix: 16))")
        }
        // Every entry is a supplement radical mapped into the unified blocks; NFKC agrees where it has a mapping.
        for (radical, ideograph) in PDFToUnicodeRepair.supplement {
            #expect((0x2E80...0x2EF3).contains(radical))
            #expect((0x3400...0x9FFF).contains(ideograph))
            let nfkc = String(Character(Unicode.Scalar(radical)!)).precomposedStringWithCompatibilityMapping
            if nfkc.unicodeScalars.first?.value != radical { #expect(nfkc.unicodeScalars.first?.value == ideograph) }
        }
        #expect(PDFToUnicodeRepair.ideograph(for: 0x4E00) == nil)
        #expect(PDFToUnicodeRepair.ideograph(for: 0x41) == nil)
    }

    @Test func cmapFormsAreAllRepaired() {
        let cmap = """
        2 beginbfchar
        <0003> <2ecb>
        <0004> <2f002f42>
        endbfchar
        3 beginbfrange
        <54><56><2f9b>
        <10> <11> [<2ed4> <0041>]
        <20><22><0061>
        endbfrange
        """
        let fixed = PDFToUnicodeRepair.repairedCMap(cmap) ?? ""
        #expect(fixed.contains("<0003> <8f66>"))       // ⻋ → 车
        #expect(fixed.contains("<0004> <4e006587>"))   // ⼀⽂ → 一文 (multi-unit destination)
        #expect(fixed.contains("<54> <54> <8d70>"))    // ⾛⾜⾝ range → 走 足 身
        #expect(fixed.contains("<55> <55> <8db3>"))
        #expect(fixed.contains("<56> <56> <8eab>"))
        #expect(fixed.contains("<10> <11> [<95e8> <0041>]"))  // array form
        #expect(fixed.contains("<20><22><0061>"))      // untouched range kept as written
        #expect(fixed.contains("5 beginbfrange"))
        #expect(!fixed.lowercased().contains("<2e") && !fixed.lowercased().contains("<2f"))
    }

    @Test func bigBlocksAreSplitAt100() {
        let entries = (0..<150).map { String(format: "<%04x> <2ecb>", $0) }.joined(separator: "\n")
        let fixed = PDFToUnicodeRepair.repairedCMap("150 beginbfchar\n\(entries)\nendbfchar") ?? ""
        #expect(fixed.contains("100 beginbfchar"))
        #expect(fixed.contains("50 beginbfchar"))
        #expect(fixed.components(separatedBy: "<8f66>").count == 151)
    }

    /// Supplement radicals in a real PDF (bold font included) read as unified ideographs after the repair.
    @Test func pdfWithSupplementRadicalsReadsIdeographs() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 500, height: 120)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (i, name) in ["PingFangSC-Regular", "PingFangSC-Semibold", "Songti SC"].enumerated() {
            let font = CTFontCreateWithName(name as CFString, 18, nil)
            // Radicals drawn on purpose, so the CMap names them exactly as the bug does.
            let text = NSAttributedString(string: "装\u{2ECB} \u{2F00}\u{2F42} \u{2EC5}\u{2ED3}\u{2ED4}",
                                          attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 10, y: 90 - CGFloat(i) * 30)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.endPDFPage()
        context.closePDF()

        let original = try #require(PDFDocument(data: data as Data)?.dataRepresentation())
        let document = try #require(PDFDocument(data: PDFToUnicodeRepair.repaired(original)))
        let string = document.string ?? ""
        #expect(string.contains("装车"))
        #expect(string.contains("一文"))
        #expect(string.contains("见长门"))
        #expect(!string.unicodeScalars.contains { (0x2E80...0x2FDF).contains($0.value) })
    }
}
