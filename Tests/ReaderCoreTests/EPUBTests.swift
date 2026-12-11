import CoreText
import Foundation
import PDFKit
import Testing
@testable import ReaderCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "epub", subdirectory: "Fixtures/epub"))
    return try Data(contentsOf: url)
}

@Suite struct ZIPArchiveTests {
    @Test func readsStoredAndDeflatedEntries() throws {
        let zip = try ZIPArchive(data: fixture("epub3"))
        #expect(try zip.data(for: "mimetype") == Data("application/epub+zip".utf8))
        let chapter = try #require(try zip.data(for: "OEBPS/text/ch3.xhtml"))
        #expect(String(decoding: chapter, as: UTF8.self).contains("Paragraph 60 of the long chapter"))
        let png = try #require(try zip.data(for: "OEBPS/images/dot.png"))
        #expect(png.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func dropsPathTraversalEntries() throws {
        let zip = try ZIPArchive(data: fixture("traversal"))
        #expect(!zip.entries.contains { $0.path.contains("..") || $0.path.contains("evil") || $0.path.hasPrefix("/") })
        #expect(zip.contains("OEBPS/content.opf"))
        #expect(ZIPArchive.safePath("a/./b//c.xhtml") == "a/b/c.xhtml")
        #expect(ZIPArchive.safePath("a/../../x") == nil)
        #expect(ZIPArchive.safePath("/etc/passwd") == nil)
    }

    @Test func rejectsCorruptAndNonZipData() throws {
        #expect(throws: ZIPArchive.Failure.malformed) { try ZIPArchive(data: fixture("corrupt")) }
        #expect(throws: ZIPArchive.Failure.malformed) { try ZIPArchive(data: Data("not a zip at all, just text".utf8)) }
    }

    /// Two 200 MB entries: each under the per-entry cap, together over the 300 MB total cap.
    @Test func totalSizeCapIs300MB() {
        #expect(ZIPArchive.maxTotalSize == 300_000_000)
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        func central(_ name: String, size: Int) -> [UInt8] {
            var b = le(0x02014b50, 4) + [UInt8](repeating: 0, count: 42)
            b.replaceSubrange(20..<24, with: le(1000, 4))
            b.replaceSubrange(24..<28, with: le(size, 4))
            b.replaceSubrange(28..<30, with: le(name.utf8.count, 2))
            return b + Array(name.utf8)
        }
        func zip(_ sizes: [Int]) -> Data {
            let cd = sizes.enumerated().flatMap { central("f\($0.offset).bin", size: $0.element) }
            var eocd = le(0x06054b50, 4) + [UInt8](repeating: 0, count: 18)
            eocd.replaceSubrange(8..<10, with: le(sizes.count, 2))
            eocd.replaceSubrange(10..<12, with: le(sizes.count, 2))
            eocd.replaceSubrange(12..<16, with: le(cd.count, 4))
            return Data(cd + eocd)  // central directory at offset 0
        }
        #expect(throws: ZIPArchive.Failure.tooLarge) { try ZIPArchive(data: zip([200_000_000, 200_000_000])) }
        #expect((try? ZIPArchive(data: zip([100_000_000, 150_000_000])))?.entries.count == 2)
    }

    @Test func inflateRejectsSizeMismatch() {
        #expect(throws: ZIPArchive.Failure.malformed) { try ZIPArchive.inflate(Data([0x03, 0x00]), size: 10) }
    }
}

@Suite struct EPUBPackageTests {
    @Test func epub3NavTitleAndSpine() throws {
        let (_, book) = try EPUBPackage.parse(data: fixture("epub3"))
        #expect(book.title == "测试之书 A Test Book")
        #expect(book.packagePath == "OEBPS/content.opf")
        #expect(book.spine == ["OEBPS/text/ch1.xhtml", "OEBPS/text/ch2.xhtml", "OEBPS/text/ch3.xhtml"])
        // The toc nav, not the landmarks nav before it.
        #expect(book.toc.map(\.title) == ["Chapter One: The Beginning", "第二章 春天", "Part Two"])
        #expect(book.toc[0].path == "OEBPS/text/ch1.xhtml" && book.toc[0].fragment == nil)
        #expect(book.toc[1].fragment == "c2")
        #expect(book.toc[1].children == [EPUBTOCEntry(title: "第一节 河边", path: "OEBPS/text/ch2.xhtml", fragment: "s21")])
        #expect(book.toc[2].path == nil)  // label-only group
        #expect(book.toc[2].children.map(\.title) == ["Chapter Three: The Long Road", "Epilogue Marker"])
        #expect(book.toc[2].children[1].fragment == "end")
    }

    @Test func epub2NCXWithEncodedAndDottedHrefs() throws {
        let (_, book) = try EPUBPackage.parse(data: fixture("epub2"))
        #expect(book.title == "EPUB Two")
        #expect(book.spine == ["OEBPS/text/part one.xhtml", "OEBPS/text/two.xhtml"])
        #expect(book.toc.map(\.title) == ["Part One", "Part Two"])
        #expect(book.toc[0].path == "OEBPS/text/part one.xhtml")
        #expect(book.toc[0].children.map(\.title) == ["Ishmael"])
        #expect(book.toc[1].path == "OEBPS/text/two.xhtml" && book.toc[1].fragment == "p2")
    }

    @Test func encryptedChapterIsProtected() throws {
        #expect(throws: EPUBError.protected) { try EPUBPackage.parse(data: fixture("drm")) }
    }

    @Test func encryptedTargetOutsideTheArchiveIsProtected() throws {
        #expect(throws: EPUBError.protected) { try EPUBPackage.parse(data: fixture("drm-unresolvable")) }
    }

    @Test func fontObfuscationIsNotDRM() throws {
        let (_, book) = try EPUBPackage.parse(data: fixture("obfuscated-font"))
        #expect(book.spine.count == 2)
    }

    /// remote.epub is the offline check for the renderer (its chapter pulls css/img/font/iframe from https).
    @Test func remoteFixtureParsesWithItsRemoteReferencesInPlace() throws {
        let (zip, book) = try EPUBPackage.parse(data: fixture("remote"))
        #expect(book.spine == ["OEBPS/text/ch1.xhtml"])
        let chapter = String(decoding: try #require(try zip.data(for: "OEBPS/text/ch1.xhtml")), as: UTF8.self)
        #expect(chapter.contains("<img src=\"https://example.com/x.png\""))
        #expect(chapter.contains("<link rel=\"stylesheet\" href=\"http://example.com/remote.css\""))
    }

    /// preconnect / dns-prefetch / prefetch / preload / prerender links are removed before WebKit sees the chapter.
    @Test func networkHintLinksAreRemoved() throws {
        let (zip, _) = try EPUBPackage.parse(data: fixture("remote"))
        let chapter = String(decoding: try #require(try zip.data(for: "OEBPS/text/ch1.xhtml")), as: UTF8.self)
        #expect(chapter.contains("preconnect") && chapter.contains("prerender"))
        let cleaned = EPUBPackage.removingNetworkHints(chapter)
        for word in ["preconnect", "dns-prefetch", "prefetch", "preload", "prerender", "</link>"] {
            #expect(!cleaned.lowercased().contains(word), "\(word) left in chapter")
        }
        #expect(cleaned.contains("<link rel=\"stylesheet\" href=\"http://example.com/remote.css\"/>"))
        #expect(cleaned.contains("<h1>Offline Only</h1>"))
        let plain = "<p>no links</p>"
        #expect(EPUBPackage.removingNetworkHints(plain) == plain)
    }

    /// Hints go in any charset: GBK and Shift_JIS byte for byte (other bytes untouched), UTF-16 with its BOM.
    @Test func networkHintLinksAreRemovedInAnyCharset() throws {
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let sjis = String.Encoding.shiftJIS
        let html = """
        <?xml version="1.0" encoding="ENC"?><html><head><link rel="dns-prefetch" href="//evil.example"/>\
        <LINK REL='preload' href="http://x/y.css"><link rel="stylesheet" href="a.css"/></head><body><p>中文表示ソ</p></body></html>
        """
        for (encoding, name) in [(gbkEncoding, "gb18030"), (sjis, "shift_jis")] {
            let data = try #require(html.replacingOccurrences(of: "ENC", with: name).data(using: encoding))
            #expect(String(data: data, encoding: .utf8) == nil)  // really not UTF-8
            let cleaned = EPUBPackage.removingNetworkHints(data: data)
            let text = try #require(String(data: cleaned, encoding: encoding))
            #expect(!text.contains("prefetch") && !text.lowercased().contains("preload"))
            #expect(text.contains("<link rel=\"stylesheet\" href=\"a.css\"/>") && text.contains("中文表示ソ"))
        }
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(try #require(html.data(using: .utf16LittleEndian)))
        let cleaned16 = EPUBPackage.removingNetworkHints(data: utf16)
        #expect(cleaned16.prefix(2) == Data([0xFF, 0xFE]))
        let text16 = try #require(String(data: cleaned16.dropFirst(2), encoding: .utf16LittleEndian))
        #expect(!text16.contains("prefetch") && text16.contains("中文表示ソ"))
        let plain = Data("<p>no links</p>".utf8)
        #expect(EPUBPackage.removingNetworkHints(data: plain) == plain)
    }

    @Test func wellFormedXMLCheck() {
        #expect(EPUBPackage.isWellFormedXML(Data("<html><body><p>a&nbsp;b</p></body></html>".utf8)))
        #expect(!EPUBPackage.isWellFormedXML(Data("<html><body><p>a<br>b</p></body></html>".utf8)))
        #expect(!EPUBPackage.isWellFormedXML(Data("<html><body><p>Tom & Jerry</p></body></html>".utf8)))
    }

    @Test func corruptIsUnreadable() throws {
        #expect(throws: EPUBError.unreadable) { try EPUBPackage.parse(data: fixture("corrupt")) }
        #expect(throws: EPUBError.unreadable) { try EPUBPackage.parse(data: Data()) }
    }

    @Test func resolvesHrefsSafely() {
        #expect(EPUBPackage.resolve(href: "../images/a%20b.png#x", relativeTo: "OEBPS/text")! == ("OEBPS/images/a b.png", "x"))
        #expect(EPUBPackage.resolve(href: "../../../x", relativeTo: "OEBPS") == nil)
        #expect(EPUBPackage.resolve(href: "https://example.com/a.html", relativeTo: "OEBPS") == nil)
        #expect(EPUBPackage.resolve(href: "#only", relativeTo: "OEBPS") == nil)
    }
}

@Suite struct EPUBEntityTests {
    @Test func htmlEntitiesBecomeNumericReferences() {
        let input = Data("<p>a&nbsp;b &amp; &eacute;t&eacute; &mdash; &bogus; &lt;</p>".utf8)
        let out = String(decoding: EPUBPackage.xmlSafeEntities(input), as: UTF8.self)
        #expect(out == "<p>a&#160;b &amp; &#233;t&#233; &#8212;   &lt;</p>")
        let plain = Data("<p>no entities</p>".utf8)
        #expect(EPUBPackage.xmlSafeEntities(plain) == plain)
    }
}

@Suite struct PDFToUnicodeRepairTests {
    @Test func cmapRadicalDestinationsAreMapped() {
        let cmap = """
        1 begincodespacerange
        <00><FF>
        endcodespacerange
        2 beginbfchar
        <2f06> <2f06>
        <22> <2f00>
        endbfchar
        3 beginbfrange
        <21><21><7b2c>
        <26><26><2f06>
        <23> <23> <2f54>
        <24> <25> <2f06>
        endbfrange
        """
        let fixed = PDFToUnicodeRepair.repairedCMap(cmap) ?? ""
        #expect(fixed.contains("<2f06> <4e8c>"))  // source code untouched, destination mapped
        #expect(fixed.contains("<22> <4e00>"))
        #expect(fixed.contains("<23> <23> <6c34>"))
        #expect(fixed.contains("<26> <26> <4e8c>"))
        #expect(fixed.contains("<24> <24> <4e8c>"))  // multi-code range touching a radical: split into single codes
        #expect(fixed.contains("<25> <25> <4ea0>"))  // ⼇ → 亠
        #expect(fixed.contains("5 beginbfrange"))  // count rewritten
        #expect(PDFToUnicodeRepair.repairedCMap("2 beginbfchar\n<21> <7b2c>\nendbfchar") == nil)
    }

    /// Core Graphics writes 二 in Songti as ⼆ (KANGXI RADICAL TWO); after the repair PDFKit reads 二.
    @Test func pdfKitOutputReadsRealIdeographs() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 100)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Songti SC" as CFString, 20, nil)
        let text = NSAttributedString(string: "第二章 一节 孩子 河水 abc",
                                      attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 10, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()

        let original = try #require(PDFDocument(data: data as Data)?.dataRepresentation())
        let repaired = PDFToUnicodeRepair.repaired(original)
        let document = try #require(PDFDocument(data: repaired))
        #expect(document.pageCount == 1)
        let string = document.string ?? ""
        #expect(string.contains("第二章"))
        #expect(string.contains("孩子"))
        #expect(string.contains("abc"))
        #expect(!string.unicodeScalars.contains { (0x2F00...0x2FDF).contains($0.value) })
    }

    @Test func nonPDFComesBackUnchanged() {
        let junk = Data("hello".utf8)
        #expect(PDFToUnicodeRepair.repaired(junk) == junk)
        #expect(PDFToUnicodeRepair.repaired(Data()) == Data())
        // An xref section claiming more entries than it has: unchanged, no crash.
        let short = Data("%PDF-1.4\n1 0 obj\n<< /ToUnicode 1 0 R >>\nendobj\nxref\n0 3\n0000000000 65535 f \n0000000009 00000 n \ntrailer\n<< /Size 3 >>\nstartxref\n47\n%%EOF\n".utf8)
        #expect(PDFToUnicodeRepair.repaired(short) == short)
    }
}
