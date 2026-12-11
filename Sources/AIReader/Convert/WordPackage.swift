import Compression
import Foundation

// OWNER: Stage 5 Worker A. The parts of a .docx that macOS's own importer ignores: heading styles (styles.xml,
// pStyle / outlineLvl) and DrawingML pictures. Read straight from the ZIP package, offline, off the main actor.

/// A minimal read-only ZIP reader (stored + deflate), enough for an Office Open XML package.
nonisolated struct WordZip {
    private struct Entry { let method: UInt16; let compressedSize: Int; let size: Int; let localOffset: Int }
    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]

    init?(data: Data) {
        bytes = [UInt8](data)
        let n = bytes.count
        guard n >= 22, bytes[0] == 0x50, bytes[1] == 0x4B else { return nil }
        // End of central directory: last 22 bytes, or earlier if there is a comment (max 64 KiB).
        var eocd = -1
        var i = n - 22
        while i >= max(0, n - 22 - 65_535) {
            if u32(i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        let count = Int(u16(eocd + 10))
        var p = Int(u32(eocd + 16))
        for _ in 0..<count {
            guard p + 46 <= n, u32(p) == 0x0201_4B50 else { return nil }
            let nameLen = Int(u16(p + 28)), extraLen = Int(u16(p + 30)), commentLen = Int(u16(p + 32))
            guard p + 46 + nameLen <= n else { return nil }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            entries[name] = Entry(method: u16(p + 10), compressedSize: Int(u32(p + 20)), size: Int(u32(p + 24)),
                                  localOffset: Int(u32(p + 42)))
            p += 46 + nameLen + extraLen + commentLen
        }
        guard !entries.isEmpty else { return nil }
    }

    /// Largest part read (a picture or the XML): a real document's pictures are a few MB each; anything bigger is
    /// skipped rather than expanded into memory.
    static let maxPartSize = 50 << 20

    func contains(_ name: String) -> Bool { entries[name] != nil }

    /// The uncompressed bytes of one part, or nil if missing or damaged.
    func data(_ name: String) -> Data? {
        guard let e = entries[name], e.localOffset + 30 <= bytes.count, u32(e.localOffset) == 0x0403_4B50 else { return nil }
        let start = e.localOffset + 30 + Int(u16(e.localOffset + 26)) + Int(u16(e.localOffset + 28))
        guard start + e.compressedSize <= bytes.count, e.size <= Self.maxPartSize else { return nil }
        switch e.method {
        case 0: return Data(bytes[start..<(start + e.compressedSize)])
        case 8:
            if e.size == 0 { return Data() }
            var out = [UInt8](repeating: 0, count: e.size)
            let written = bytes.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what ZIP stores.
                    compression_decode_buffer(dst.baseAddress!, e.size, src.baseAddress! + start, e.compressedSize,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            return written == e.size ? Data(out) : nil
        default: return nil
        }
    }

    private func u16(_ i: Int) -> UInt16 { UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 }
    private func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}

/// One `w:p` of the main document, in document order.
nonisolated struct WordParagraph {
    struct Picture { var relID: String; var size: CGSize? }
    var text = ""
    var styleID: String?
    var outlineLevel: Int?
    var pictures: [Picture] = []
    var inTable = false
}

/// What the importer misses, gathered from the package.
nonisolated struct WordPackageInfo {
    struct Style { var name = ""; var basedOn: String?; var outlineLevel: Int?; var halfPoints: Int?; var bold: Bool? }

    var paragraphs: [WordParagraph] = []
    var styles: [String: Style] = [:]
    /// Image relationship id → package part name.
    var images: [String: String] = [:]
    /// The document or its styles name a Times font. When not, Times in the import is only AppKit's fallback for
    /// "no font set" and is replaced by the system font (Word's own default is a sans).
    var namesTimes = false

    init(zip: WordZip) {
        let main = Self.mainPart(zip)
        let folder = (main as NSString).deletingLastPathComponent
        let relsName = folder + "/_rels/" + (main as NSString).lastPathComponent + ".rels"
        var stylesPart = folder + "/styles.xml"
        if let rels = zip.data(relsName) {
            for r in WordXML.relationships(rels) where r.external == false {
                let path = Self.resolve(r.target, in: folder)
                if r.type.hasSuffix("/image") { images[r.id] = path }
                if r.type.hasSuffix("/styles") { stylesPart = path }
            }
        }
        if let s = zip.data(stylesPart) { styles = WordXML.styles(s) }
        if let d = zip.data(main) { paragraphs = WordXML.paragraphs(d) }
        let times = Data("Times".utf8)
        namesTimes = [main, stylesPart].contains { zip.data($0)?.range(of: times) != nil }
    }

    /// Heading level 1…6 of a paragraph: direct outline level, else its style's (through basedOn), else a
    /// "heading N" / "标题 N" style name.
    func headingLevel(of p: WordParagraph) -> Int? {
        if let l = p.outlineLevel { return (0...5).contains(l) ? l + 1 : nil }
        var id = p.styleID
        var hops = 0
        while let sid = id, let style = styles[sid], hops < 12 {
            if let l = style.outlineLevel { return (0...5).contains(l) ? l + 1 : nil }
            if let l = Self.levelFromName(style.name) { return l }
            id = style.basedOn
            hops += 1
        }
        if let sid = p.styleID, styles[sid] == nil { return Self.levelFromName(sid) }
        return nil
    }

    /// Font size (points) and bold of a style, through basedOn.
    func styleFont(_ id: String?) -> (size: CGFloat?, bold: Bool?) {
        var size: CGFloat?, bold: Bool?
        var id = id
        var hops = 0
        while let sid = id, let style = styles[sid], hops < 12 {
            if size == nil, let h = style.halfPoints { size = CGFloat(h) / 2 }
            if bold == nil { bold = style.bold }
            id = style.basedOn
            hops += 1
        }
        return (size, bold)
    }

    private static func levelFromName(_ name: String) -> Int? {
        let lower = name.lowercased().replacingOccurrences(of: " ", with: "")
        for prefix in ["heading", "标题"] where lower.hasPrefix(prefix) {
            if let n = Int(lower.dropFirst(prefix.count)), (1...6).contains(n) { return n }
        }
        return nil
    }

    private static func mainPart(_ zip: WordZip) -> String {
        if let rels = zip.data("_rels/.rels"),
           let r = WordXML.relationships(rels).first(where: { $0.type.hasSuffix("/officeDocument") }) {
            let path = resolve(r.target, in: "")
            if zip.contains(path) { return path }
        }
        return "word/document.xml"
    }

    private static func resolve(_ target: String, in folder: String) -> String {
        var parts = target.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for c in target.split(separator: "/") {
            if c == ".." { _ = parts.popLast() } else if c != "." { parts.append(String(c)) }
        }
        return parts.joined(separator: "/")
    }
}

/// SAX passes over the package's XML parts. Prefixes are stripped, so `w:`, `wp:`, `a:` etc. need no namespace setup.
nonisolated enum WordXML {
    struct Relationship { var id: String; var type: String; var target: String; var external: Bool }

    static func relationships(_ data: Data) -> [Relationship] {
        let h = Handler()
        var out: [Relationship] = []
        h.onStart = { name, a in
            if name == "Relationship", let id = a["Id"], let target = a["Target"] {
                out.append(Relationship(id: id, type: a["Type"] ?? "", target: target, external: a["TargetMode"] == "External"))
            }
        }
        h.run(data)
        return out
    }

    static func styles(_ data: Data) -> [String: WordPackageInfo.Style] {
        let h = Handler()
        var out: [String: WordPackageInfo.Style] = [:]
        var current: (id: String, style: WordPackageInfo.Style)?
        var inRunProps = 0
        h.onStart = { name, a in
            switch name {
            case "style":
                current = a["type"] == "paragraph" ? (a["styleId"] ?? "", WordPackageInfo.Style()) : nil
            case "name": current?.style.name = a["val"] ?? ""
            case "basedOn": current?.style.basedOn = a["val"]
            case "outlineLvl": current?.style.outlineLevel = a["val"].flatMap { Int($0) }
            case "rPr": inRunProps += 1
            case "sz" where inRunProps > 0: current?.style.halfPoints = a["val"].flatMap { Int($0) }
            case "b" where inRunProps > 0: current?.style.bold = !["0", "false", "off"].contains(a["val"] ?? "1")
            default: break
            }
        }
        h.onEnd = { name in
            if name == "rPr" { inRunProps -= 1 }
            if name == "style", let c = current { if !c.id.isEmpty { out[c.id] = c.style }; current = nil }
        }
        h.run(data)
        return out
    }

    static func paragraphs(_ data: Data) -> [WordParagraph] {
        let h = Handler()
        var out: [WordParagraph] = []
        var stack: [WordParagraph] = []
        var tableDepth = 0, fallbackDepth = 0, deletedDepth = 0
        var inText = false
        var extent: CGSize?
        h.onStart = { name, a in
            switch name {
            case "p":
                var p = WordParagraph()
                p.inTable = tableDepth > 0
                stack.append(p)
            case "tbl": tableDepth += 1
            case "Fallback": fallbackDepth += 1
            case "del": deletedDepth += 1
            case "t": inText = fallbackDepth == 0 && deletedDepth == 0
            case "pStyle": if !stack.isEmpty, fallbackDepth == 0 { stack[stack.count - 1].styleID = a["val"] }
            case "outlineLvl": if !stack.isEmpty { stack[stack.count - 1].outlineLevel = a["val"].flatMap { Int($0) } }
            case "extent":
                if let cx = a["cx"].flatMap(Double.init), let cy = a["cy"].flatMap(Double.init), cx > 0, cy > 0 {
                    extent = CGSize(width: cx / 12_700, height: cy / 12_700)  // EMU → points
                }
            case "blip", "imagedata":
                guard fallbackDepth == 0, !stack.isEmpty, let id = a["embed"] ?? a["id"] else { break }
                stack[stack.count - 1].pictures.append(.init(relID: id, size: extent))
                extent = nil
            default: break
            }
        }
        h.onText = { s in if inText, !stack.isEmpty { stack[stack.count - 1].text += s } }
        h.onEnd = { name in
            switch name {
            case "p": if let p = stack.popLast() { out.append(p) }
            case "tbl": tableDepth -= 1
            case "Fallback": fallbackDepth -= 1
            case "del": deletedDepth -= 1
            case "t": inText = false
            default: break
            }
        }
        h.run(data)
        return out
    }

    /// Single-use XMLParser delegate; every callback runs synchronously on the calling thread inside `run`.
    private final class Handler: NSObject, XMLParserDelegate {
        var onStart: (String, [String: String]) -> Void = { _, _ in }
        var onEnd: (String) -> Void = { _ in }
        var onText: (String) -> Void = { _ in }

        func run(_ data: Data) {
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
        }

        private static func local(_ name: String) -> String {
            guard let i = name.lastIndex(of: ":") else { return name }
            return String(name[name.index(after: i)...])
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            var attrs: [String: String] = [:]
            for (k, v) in attributeDict { attrs[Self.local(k)] = v }
            onStart(Self.local(elementName), attrs)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            onEnd(Self.local(elementName))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { onText(string) }
    }
}
