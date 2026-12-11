import Foundation

/// Why an .epub can't be laid out.
public enum EPUBError: Error, Equatable, Sendable {
    /// Not a ZIP, no container/OPF, or the package can't be parsed.
    case unreadable
    /// DRM: encrypted content documents (Adobe ADEPT, Apple FairPlay, …).
    case protected
    /// A valid package without any chapter to show.
    case empty
}

/// One table-of-contents entry: a label pointing at an archive path (and maybe an anchor inside it).
public struct EPUBTOCEntry: Sendable, Equatable {
    public var title: String
    /// Archive path of the target document, nil for a label-only group heading.
    public var path: String?
    public var fragment: String?
    public var children: [EPUBTOCEntry]

    public init(title: String, path: String?, fragment: String? = nil, children: [EPUBTOCEntry] = []) {
        self.title = title
        self.path = path
        self.fragment = fragment
        self.children = children
    }
}

/// The parts of an EPUB package the reader needs: title, chapters in reading order, table of contents.
public struct EPUBPackage: Sendable {
    public let title: String?
    /// Archive path of the OPF file.
    public let packagePath: String
    /// Archive paths of the spine documents, in reading order.
    public let spine: [String]
    public let toc: [EPUBTOCEntry]

    /// Parses an in-memory .epub. Throws `EPUBError`.
    public static func parse(data: Data) throws -> (archive: ZIPArchive, package: EPUBPackage) {
        let archive: ZIPArchive
        do { archive = try ZIPArchive(data: data) } catch { throw EPUBError.unreadable }
        return (archive, try parse(archive: archive))
    }

    public static func parse(archive: ZIPArchive) throws -> EPUBPackage {
        // 1. container.xml → OPF path.
        guard let container = try? archive.data(for: "META-INF/container.xml"),
              let opfHref = XMLScan(container).elements.first(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let opfPath = resolve(href: opfHref, relativeTo: "")?.path,
              let opfData = try? archive.data(for: opfPath)
        else { throw EPUBError.unreadable }

        // 2. OPF: title, manifest, spine.
        let opf = XMLScan(opfData)
        guard opf.ok else { throw EPUBError.unreadable }
        let opfDir = directory(of: opfPath)
        var manifest: [String: (path: String, type: String, properties: String)] = [:]
        var spineIDs: [String] = []
        var ncxID: String?
        var title: String?
        for element in opf.elements {
            switch element.name {
            case "item":
                guard let id = element.attributes["id"], let href = element.attributes["href"],
                      let target = resolve(href: href, relativeTo: opfDir) else { continue }
                manifest[id] = (target.path, element.attributes["media-type"] ?? "", element.attributes["properties"] ?? "")
            case "itemref":
                if let id = element.attributes["idref"] { spineIDs.append(id) }
            case "spine":
                ncxID = element.attributes["toc"]
            case "title" where title == nil && element.inMetadata:
                let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { title = text }
            default: break
            }
        }
        let spine = spineIDs.compactMap { manifest[$0]?.path }.filter { archive.contains($0) }

        // 3. DRM before anything else is shown.
        let contentDocuments = Set(spine).union(manifest.values.filter { $0.type.contains("html") }.map(\.path))
        if isProtected(archive: archive, contentDocuments: contentDocuments) { throw EPUBError.protected }
        guard !spine.isEmpty else { throw EPUBError.empty }

        // 4. Table of contents: EPUB 3 nav document, else EPUB 2 NCX.
        var toc: [EPUBTOCEntry] = []
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let navData = try? archive.data(for: nav.path) {
            toc = parseNav(navData, path: nav.path)
        }
        if toc.isEmpty {
            let ncx = ncxID.flatMap { manifest[$0] }
                ?? manifest.values.first { $0.type == "application/x-dtbncx+xml" }
            if let ncx, let ncxData = try? archive.data(for: ncx.path) { toc = parseNCX(ncxData, path: ncx.path) }
        }
        return EPUBPackage(title: title, packagePath: opfPath, spine: spine, toc: toc)
    }

    // MARK: - DRM

    /// Font obfuscation (IDPF, Adobe) is not DRM; anything else encrypting a content document is.
    static func isProtected(archive: ZIPArchive, contentDocuments: Set<String>) -> Bool {
        if archive.contains("META-INF/rights.xml") || archive.contains("META-INF/sinf.xml") { return true }
        guard let data = try? archive.data(for: "META-INF/encryption.xml") else { return false }
        let scan = XMLScan(data)
        guard scan.ok else { return true }
        let obfuscation: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
        var algorithm: String?
        for element in scan.elements {
            switch element.name {
            case "EncryptedData": algorithm = nil
            case "EncryptionMethod": algorithm = element.attributes["Algorithm"]
            case "CipherReference":
                guard let uri = element.attributes["URI"] else { continue }
                if let algorithm, obfuscation.contains(algorithm) { continue }
                // Real encryption of something we can't place (absolute, `..`, a scheme): assume it's content.
                guard let target = resolve(href: uri, relativeTo: "") else { return true }
                if contentDocuments.contains(target.path) || target.path.lowercased().hasSuffix("html") { return true }
            default: break
            }
        }
        return false
    }

    // MARK: - Table of contents

    /// EPUB 3: `<nav epub:type="toc">` → nested `<ol><li><a href>`.
    static func parseNav(_ data: Data, path: String) -> [EPUBTOCEntry] {
        let builder = NavBuilder(baseDirectory: directory(of: path))
        let parser = XMLParser(data: XMLScan.cleaned(data))
        parser.delegate = builder
        parser.parse()
        return builder.result
    }

    /// EPUB 2: nested `<navPoint><navLabel><text/></navLabel><content src/>`.
    static func parseNCX(_ data: Data, path: String) -> [EPUBTOCEntry] {
        let builder = NCXBuilder(baseDirectory: directory(of: path))
        let parser = XMLParser(data: XMLScan.cleaned(data))
        parser.delegate = builder
        parser.parse()
        return builder.result
    }

    /// The HTML without `<link>` tags whose `rel` asks the browser to reach the network ahead of time
    /// (preconnect, dns-prefetch, prefetch, preload, modulepreload, prerender). Content rule lists may not cover
    /// these hints, so they are removed before WebKit ever sees the chapter.
    public static func removingNetworkHints(_ html: String) -> String {
        guard html.range(of: "<link", options: .caseInsensitive) != nil else { return html }
        let hints = ["preconnect", "prefetch", "preload", "prerender"]
        let rel = #/(?i)\brel\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/#
        let link = #/(?i)<link\b[^>]*>(?:\s*</link\s*>)?/#
        return html.replacing(link) { (match: Regex<Substring>.Match) -> String in
            let tag = String(match.output)
            guard let r = tag.firstMatch(of: rel) else { return tag }
            let value = String(r.output.1 ?? r.output.2 ?? r.output.3 ?? "").lowercased()
            return hints.contains { value.contains($0) } ? "" : tag
        }
    }

    /// The document with HTML named entities turned into numeric references (XHTML chapters often use `&nbsp;`,
    /// which an XML parser rejects).
    public static func xmlSafeEntities(_ data: Data) -> Data { XMLScan.cleaned(data) }

    /// `removingNetworkHints` on a chapter's bytes, whatever charset it declares (see `editingText`).
    public static func removingNetworkHints(data: Data) -> Data { editingText(data, removingNetworkHints) }

    /// Applies a plain-text edit (one that only removes markup or inserts ASCII) to a chapter in any charset:
    /// UTF-16 with a byte-order mark is decoded and written back as UTF-16; valid UTF-8 as UTF-8; anything else
    /// (GBK, Big5, Shift_JIS, EUC-KR, Windows-125x… all ASCII-compatible: `<`, `>`, quotes and tag names are single
    /// ASCII bytes there) byte for byte through Latin-1, so every other byte comes back unchanged.
    public static func editingText(_ data: Data, _ edit: (String) -> String) -> Data {
        let bom = Array(data.prefix(2))
        if bom == [0xFF, 0xFE] || bom == [0xFE, 0xFF] {
            let encoding: String.Encoding = bom == [0xFF, 0xFE] ? .utf16LittleEndian : .utf16BigEndian
            guard let text = String(data: data.dropFirst(2), encoding: encoding),
                  let body = edit(text).data(using: encoding) else { return data }
            return Data(bom) + body
        }
        if let text = String(data: data, encoding: .utf8) { return Data(edit(text).utf8) }
        guard let text = String(data: data, encoding: .isoLatin1), let out = edit(text).data(using: .isoLatin1)
        else { return data }
        return out
    }

    /// Whether a chapter is well-formed XML (in the charset it declares; HTML named entities allowed). WebKit stops
    /// rendering an XHTML file at its first XML error, so a chapter that isn't is loaded as tolerant HTML instead.
    /// No DTD or external entity is fetched.
    public static func isWellFormedXML(_ data: Data) -> Bool {
        let parser = XMLParser(data: XMLScan.cleaned(data))
        parser.shouldResolveExternalEntities = false
        return parser.parse()
    }

    // MARK: - Paths

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// An href (relative to `base`, a directory inside the archive) → normalized archive path + fragment.
    /// Nil for external links or anything escaping the archive root.
    public static func resolve(href: String, relativeTo base: String) -> (path: String, fragment: String?)? {
        var raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
        var fragment: String?
        if let hash = raw.firstIndex(of: "#") {
            let f = String(raw[raw.index(after: hash)...])
            fragment = f.isEmpty ? nil : (f.removingPercentEncoding ?? f)
            raw = String(raw[..<hash])
        }
        if let q = raw.firstIndex(of: "?") { raw = String(raw[..<q]) }
        if raw.contains(":") || raw.hasPrefix("/") { return nil }  // scheme (http:, data:, …) or absolute
        let decoded = raw.removingPercentEncoding ?? raw
        if decoded.isEmpty { return nil }  // "#anchor" alone: same document, not a target here
        var parts = base.split(separator: "/").map(String.init)
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        guard !parts.isEmpty else { return nil }
        return (parts.joined(separator: "/"), fragment)
    }
}

// MARK: - XML helpers

/// A flat list of elements (local names, attributes keyed by qualified name, direct text) for small XML files.
struct XMLScan {
    struct Element {
        let name: String
        let attributes: [String: String]
        var text: String
        let inMetadata: Bool
    }

    let elements: [Element]
    let ok: Bool

    init(_ data: Data) {
        let collector = Collector()
        let parser = XMLParser(data: Self.cleaned(data))
        parser.shouldProcessNamespaces = true
        parser.delegate = collector
        ok = parser.parse()
        elements = collector.elements
    }

    /// Replaces HTML named entities (undefined in XML without the DTD) with numeric references, so XMLParser and
    /// WebKit's XHTML parser don't stop at `&nbsp;`. Unknown names become a space.
    static func cleaned(_ data: Data) -> Data {
        guard data.firstRange(of: Data("&".utf8)) != nil, let text = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: "&([A-Za-z][A-Za-z0-9]*);") else { return data }
        let ns = text as NSString
        var out = ""
        var last = 0
        var changed = false
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            guard !["amp", "lt", "gt", "quot", "apos"].contains(name) else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += HTMLEntities.scalar(named: name).map { "&#\($0.value);" } ?? " "
            last = match.range.location + match.range.length
            changed = true
        }
        guard changed else { return data }
        out += ns.substring(from: last)
        return Data(out.utf8)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var elements: [Element] = []
        private var stack: [Int] = []
        private var metadataDepth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            if name == "metadata" { metadataDepth += 1 }
            elements.append(Element(name: name, attributes: attributes, text: "", inMetadata: metadataDepth > 0))
            stack.append(elements.count - 1)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "metadata" { metadataDepth -= 1 }
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if let top = stack.last { elements[top].text += string }
        }
    }
}

/// Builds the nested TOC from an EPUB 3 nav document.
private final class NavBuilder: NSObject, XMLParserDelegate {
    let baseDirectory: String
    var result: [EPUBTOCEntry] = []

    private var inTOC = false
    private var navDepth = 0
    private var tocNavDepth = 0
    /// One list of finished entries per open `<ol>`; the open `<li>` per level.
    private var lists: [[EPUBTOCEntry]] = []
    private var items: [EPUBTOCEntry] = []
    private var labelDepth = 0
    private var label = ""
    private var href: String?

    init(baseDirectory: String) { self.baseDirectory = baseDirectory }

    private static func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        let name = Self.local(elementName)
        if name == "nav" {
            navDepth += 1
            let type = attributes["epub:type"] ?? attributes["type"] ?? attributes["role"] ?? ""
            if !inTOC, result.isEmpty, type.split(separator: " ").contains(where: { $0 == "toc" || $0 == "doc-toc" }) {
                inTOC = true
                tocNavDepth = navDepth
            }
            return
        }
        guard inTOC else { return }
        switch name {
        case "ol": lists.append([])
        case "li":
            items.append(EPUBTOCEntry(title: "", path: nil))
        case "a", "span":
            if labelDepth == 0 { label = ""; href = name == "a" ? attributes["href"] : nil }
            labelDepth += 1
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTOC, labelDepth > 0 { label += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let name = Self.local(elementName)
        if name == "nav" {
            if inTOC, navDepth == tocNavDepth { inTOC = false }
            navDepth -= 1
            return
        }
        guard inTOC else { return }
        switch name {
        case "a", "span":
            labelDepth = max(0, labelDepth - 1)
            if labelDepth == 0, !items.isEmpty, items[items.count - 1].title.isEmpty {
                let title = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                items[items.count - 1].title = title
                if let href, let target = EPUBPackage.resolve(href: href, relativeTo: baseDirectory) {
                    items[items.count - 1].path = target.path
                    items[items.count - 1].fragment = target.fragment
                }
            }
        case "li":
            guard let item = items.popLast() else { return }
            if !item.title.isEmpty || !item.children.isEmpty, !lists.isEmpty { lists[lists.count - 1].append(item) }
        case "ol":
            guard let list = lists.popLast() else { return }
            if items.isEmpty { result += list } else { items[items.count - 1].children += list }
        default: break
        }
    }
}

/// Builds the nested TOC from an EPUB 2 NCX file.
private final class NCXBuilder: NSObject, XMLParserDelegate {
    let baseDirectory: String
    var result: [EPUBTOCEntry] = []
    private var stack: [EPUBTOCEntry] = []
    private var inText = false
    private var inLabel = false

    init(baseDirectory: String) { self.baseDirectory = baseDirectory }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch elementName {
        case "navPoint": stack.append(EPUBTOCEntry(title: "", path: nil))
        case "navLabel": inLabel = true
        case "text": inText = inLabel && !stack.isEmpty
        case "content":
            if !stack.isEmpty, stack[stack.count - 1].path == nil, let src = attributes["src"],
               let target = EPUBPackage.resolve(href: src, relativeTo: baseDirectory) {
                stack[stack.count - 1].path = target.path
                stack[stack.count - 1].fragment = target.fragment
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { stack[stack.count - 1].title += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        switch elementName {
        case "navLabel": inLabel = false
        case "text": inText = false
        case "navPoint":
            guard var point = stack.popLast() else { return }
            point.title = point.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !point.title.isEmpty else { return }
            if stack.isEmpty { result.append(point) } else { stack[stack.count - 1].children.append(point) }
        default: break
        }
    }
}

/// The HTML named entities books actually use.
enum HTMLEntities {
    private static let table: [String: UInt32] = [
        "nbsp": 160, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "lrm": 8206, "rlm": 8207,
        "ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221,
        "bdquo": 8222, "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242,
        "Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "laquo": 171, "raquo": 187, "euro": 8364, "trade": 8482,
        "copy": 169, "reg": 174, "deg": 176, "plusmn": 177, "times": 215, "divide": 247, "middot": 183, "para": 182,
        "sect": 167, "cent": 162, "pound": 163, "yen": 165, "iexcl": 161, "iquest": 191, "shy": 173, "acute": 180,
        "uml": 168, "cedil": 184, "ordf": 170, "ordm": 186, "sup1": 185, "sup2": 178, "sup3": 179, "frac14": 188,
        "frac12": 189, "frac34": 190, "micro": 181, "not": 172, "macr": 175, "brvbar": 166, "curren": 164,
        "szlig": 223, "aelig": 230, "AElig": 198, "oslash": 248, "Oslash": 216, "eth": 240, "ETH": 208,
        "thorn": 254, "THORN": 222, "oelig": 339, "OElig": 338, "larr": 8592, "rarr": 8594, "uarr": 8593,
        "darr": 8595, "harr": 8596, "minus": 8722, "le": 8804, "ge": 8805, "ne": 8800, "infin": 8734,
        "alpha": 945, "beta": 946, "gamma": 947, "delta": 948, "pi": 960, "mu": 956, "sigma": 963, "omega": 969,
    ]
    /// `eacute`, `Ouml`, `ccedil`, …: a letter plus a combining mark, composed.
    private static let marks: [String: UInt32] = ["acute": 0x301, "grave": 0x300, "circ": 0x302, "tilde": 0x303,
                                                  "uml": 0x308, "ring": 0x30A, "cedil": 0x327, "caron": 0x30C]

    static func scalar(named name: String) -> Unicode.Scalar? {
        if let value = table[name] { return Unicode.Scalar(value) }
        guard name.count > 1, let letter = name.first, letter.isLetter, letter.isASCII else { return nil }
        guard let mark = marks[String(name.dropFirst())], let combining = Unicode.Scalar(mark) else { return nil }
        let composed = (String(letter) + String(Character(combining))).precomposedStringWithCanonicalMapping.unicodeScalars
        return composed.count == 1 ? composed.first : nil
    }
}
