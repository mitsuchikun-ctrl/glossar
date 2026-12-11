import Foundation

// OWNER: Stage 6 Worker 3 (Web pages).

/// A tolerant HTML parser for article extraction: real-world pages are not XML (XMLParser gives up on them), so this
/// tokenizes like a browser would, loosely, and builds a tree. No scripts run, nothing is fetched. Pure Swift.
final class HTMLNode {
    enum Kind { case element, text, root }

    let kind: Kind
    /// Lower-cased tag name ("" for text and root).
    let tag: String
    var attributes: [String: String]
    /// Decoded text for a text node.
    var text: String
    var children: [HTMLNode] = []
    weak var parent: HTMLNode?

    init(kind: Kind, tag: String = "", attributes: [String: String] = [:], text: String = "") {
        self.kind = kind
        self.tag = tag
        self.attributes = attributes
        self.text = text
    }

    func attr(_ name: String) -> String? { attributes[name] }

    func append(_ child: HTMLNode) {
        child.parent = self
        children.append(child)
    }

    func remove() {
        guard let parent, let i = parent.children.firstIndex(where: { $0 === self }) else { return }
        parent.children.remove(at: i)
        self.parent = nil
    }

    /// Replaces this node by its children (keeps the text, drops the wrapper).
    func unwrap() {
        guard let parent, let i = parent.children.firstIndex(where: { $0 === self }) else { return }
        for child in children { child.parent = parent }
        parent.children.replaceSubrange(i...i, with: children)
        children = []
        self.parent = nil
    }

    /// All text below this node, as is.
    var textContent: String {
        if kind == .text { return text }
        var out = ""
        collectText(into: &out)
        return out
    }

    private func collectText(into out: inout String) {
        for child in children {
            if child.kind == .text { out += child.text } else { child.collectText(into: &out) }
        }
    }

    /// Text with runs of whitespace collapsed and trimmed.
    var innerText: String { HTMLText.collapse(textContent) }

    /// Elements below this node, depth first, in document order.
    func descendants(_ tags: Set<String>? = nil) -> [HTMLNode] {
        var out: [HTMLNode] = []
        func walk(_ node: HTMLNode) {
            for child in node.children where child.kind == .element {
                if tags == nil || tags!.contains(child.tag) { out.append(child) }
                walk(child)
            }
        }
        walk(self)
        return out
    }

    func first(where predicate: (HTMLNode) -> Bool) -> HTMLNode? {
        for child in children where child.kind == .element {
            if predicate(child) { return child }
            if let hit = child.first(where: predicate) { return hit }
        }
        return nil
    }

    var classAndID: String { ((attributes["class"] ?? "") + " " + (attributes["id"] ?? "")).lowercased() }

    func hasAncestor(_ tag: String) -> Bool {
        var p = parent
        while let n = p { if n.tag == tag { return true }; p = n.parent }
        return false
    }
}

enum HTMLText {
    static func collapse(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        var pendingSpace = false
        for ch in s.unicodeScalars {
            if ch.properties.isWhitespace || ch == "\u{200B}" || ch == "\u{FEFF}" {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.unicodeScalars.append(" "); pendingSpace = false }
                out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    /// Reading weight of a text: CJK characters count double (one ideograph carries about a word).
    static func weight(_ s: String) -> Int {
        var n = 0
        for scalar in s.unicodeScalars where !scalar.properties.isWhitespace {
            n += isCJK(scalar) ? 2 : 1
        }
        return n
    }

    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FFFF: true
        default: false
        }
    }

    /// Commas and their CJK cousins: a sign of real prose.
    static func commaCount(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + ([",", "，", "、", "。", "；"].contains($1) ? 1 : 0) }
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    /// Decodes character references (`&amp;`, `&#x4E2D;`, `&nbsp;` …). Unknown ones stay as written.
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.utf8.count)
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            guard c == "&" else { out.unicodeScalars.append(c); i += 1; continue }
            var j = i + 1
            var name = ""
            while j < scalars.count, j - i <= 32, scalars[j] != ";",
                  scalars[j].properties.isAlphabetic || scalars[j].properties.numericType != nil || scalars[j] == "#" {
                name.unicodeScalars.append(scalars[j]); j += 1
            }
            let terminated = j < scalars.count && scalars[j] == ";"
            if let scalar = resolve(name) {
                out.unicodeScalars.append(scalar)
                i = terminated ? j + 1 : j
            } else {
                out.unicodeScalars.append(c)
                i += 1
            }
        }
        return out
    }

    private static func resolve(_ name: String) -> Unicode.Scalar? {
        guard !name.isEmpty else { return nil }
        if name.hasPrefix("#") {
            let body = name.dropFirst()
            let value: UInt32?
            if body.first == "x" || body.first == "X" { value = UInt32(body.dropFirst(), radix: 16) } else { value = UInt32(body) }
            guard let value, value != 0 else { return nil }
            return Unicode.Scalar(value) ?? "\u{FFFD}"
        }
        switch name {
        case "amp", "AMP": return "&"
        case "lt", "LT": return "<"
        case "gt", "GT": return ">"
        case "quot", "QUOT": return "\""
        case "apos": return "'"
        default: return HTMLEntities.scalar(named: name)
        }
    }
}

/// Tokenizer + tree builder.
enum HTMLParser {
    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                                        "param", "source", "track", "wbr", "keygen", "frame"]
    /// Content is raw text up to the matching end tag.
    static let rawTextTags: Set<String> = ["script", "style", "textarea", "title", "xmp", "noembed", "noframes", "iframe",
                                           "template", "noscript"]
    /// A new block start closes an open `<p>`.
    private static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "details", "div", "dl", "fieldset", "figcaption", "figure",
        "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre",
        "section", "table", "ul",
    ]

    static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(kind: .root)
        var stack: [HTMLNode] = [root]
        let b = Array(html.utf8)
        let n = b.count
        var i = 0
        var textStart = 0

        func flushText(_ end: Int) {
            guard end > textStart else { return }
            let raw = String(decoding: b[textStart..<end], as: UTF8.self)
            stack.last!.append(HTMLNode(kind: .text, text: HTMLText.decodeEntities(raw)))
        }
        func lower(_ c: UInt8) -> UInt8 { (c >= 65 && c <= 90) ? c + 32 : c }
        func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 12 }
        func isNameStart(_ c: UInt8) -> Bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) }
        /// Index of `needle` (lower-case ASCII) at or after `from`, case-insensitive.
        func find(_ needle: [UInt8], from: Int) -> Int? {
            guard needle.count > 0, n >= needle.count else { return nil }
            var k = from
            while k <= n - needle.count {
                if lower(b[k]) == needle[0] {
                    var m = 1
                    while m < needle.count, lower(b[k + m]) == needle[m] { m += 1 }
                    if m == needle.count { return k }
                }
                k += 1
            }
            return nil
        }
        func closeTo(_ tag: String) {
            guard let idx = stack.lastIndex(where: { $0.tag == tag }), idx > 0 else { return }
            stack.removeSubrange(idx...)
        }
        func isOpen(_ tag: String, stopAt barriers: Set<String> = ["table", "ul", "ol", "dl", "div", "section", "article"]) -> Bool {
            for node in stack.reversed() {
                if node.tag == tag { return true }
                if barriers.contains(node.tag) { return false }
            }
            return false
        }

        while i < n {
            guard b[i] == 0x3C /* < */, i + 1 < n else { i += 1; continue }
            let next = b[i + 1]
            if next == 0x21 /* ! */ {
                flushText(i)
                if i + 3 < n, b[i + 2] == 0x2D, b[i + 3] == 0x2D {  // comment
                    i = (find(Array("-->".utf8), from: i + 4).map { $0 + 3 }) ?? n
                } else {  // doctype, CDATA
                    var k = i + 2
                    while k < n, b[k] != 0x3E { k += 1 }
                    i = min(k + 1, n)
                }
                textStart = i
                continue
            }
            if next == 0x3F /* ? */ {
                flushText(i)
                var k = i + 2
                while k < n, b[k] != 0x3E { k += 1 }
                i = min(k + 1, n); textStart = i
                continue
            }
            let isEnd = next == 0x2F
            let nameStart = isEnd ? i + 2 : i + 1
            guard nameStart < n, isNameStart(b[nameStart]) else { i += 1; continue }  // "<" in text
            flushText(i)
            var k = nameStart
            while k < n, !isSpace(b[k]), b[k] != 0x3E, b[k] != 0x2F { k += 1 }
            let name = String(decoding: b[nameStart..<k].map(lower), as: UTF8.self)

            // Attributes.
            var attributes: [String: String] = [:]
            var selfClosing = false
            while k < n {
                while k < n, isSpace(b[k]) { k += 1 }
                guard k < n else { break }
                if b[k] == 0x3E { k += 1; break }
                if b[k] == 0x2F { selfClosing = true; k += 1; continue }
                let aStart = k
                while k < n, !isSpace(b[k]), b[k] != 0x3E, b[k] != 0x3D, !(b[k] == 0x2F && k + 1 < n && b[k + 1] == 0x3E) { k += 1 }
                let aName = String(decoding: b[aStart..<k].map(lower), as: UTF8.self)
                if k == aStart { k += 1; continue }
                selfClosing = false
                while k < n, isSpace(b[k]) { k += 1 }
                var value = ""
                if k < n, b[k] == 0x3D {
                    k += 1
                    while k < n, isSpace(b[k]) { k += 1 }
                    if k < n, b[k] == 0x22 || b[k] == 0x27 {
                        let quote = b[k]
                        let vStart = k + 1
                        var e = vStart
                        while e < n, b[e] != quote { e += 1 }
                        value = String(decoding: b[vStart..<min(e, n)], as: UTF8.self)
                        k = min(e + 1, n)
                    } else {
                        let vStart = k
                        while k < n, !isSpace(b[k]), b[k] != 0x3E { k += 1 }
                        value = String(decoding: b[vStart..<k], as: UTF8.self)
                    }
                }
                if attributes[aName] == nil, !isEnd { attributes[aName] = HTMLText.decodeEntities(value) }
            }
            i = k
            textStart = i

            if isEnd {
                switch name {
                case "p": if isOpen("p") { closeTo("p") } else { stack.last!.append(HTMLNode(kind: .element, tag: "p")) }
                case "br": stack.last!.append(HTMLNode(kind: .element, tag: "br"))
                default: if stack.contains(where: { $0.tag == name }) { closeTo(name) }
                }
                continue
            }

            // Implied end tags.
            if closesParagraph.contains(name), isOpen("p") { closeTo("p") }
            switch name {
            case "li": if isOpen("li", stopAt: ["ul", "ol"]) { closeTo("li") }
            case "dt", "dd":
                if isOpen("dd", stopAt: ["dl"]) { closeTo("dd") }
                if isOpen("dt", stopAt: ["dl"]) { closeTo("dt") }
            case "tr": if isOpen("tr", stopAt: ["table"]) { closeTo("tr") }
            case "td", "th":
                if isOpen("td", stopAt: ["tr", "table"]) { closeTo("td") }
                if isOpen("th", stopAt: ["tr", "table"]) { closeTo("th") }
            case "thead", "tbody", "tfoot":
                for t in ["thead", "tbody", "tfoot"] where isOpen(t, stopAt: ["table"]) { closeTo(t) }
            case "option": if isOpen("option", stopAt: ["select"]) { closeTo("option") }
            default: break
            }

            let element = HTMLNode(kind: .element, tag: name, attributes: attributes)
            stack.last!.append(element)
            if voidTags.contains(name) || selfClosing && name != "script" && name != "div" { continue }
            if rawTextTags.contains(name) {
                let end = find(Array("</\(name)".utf8), from: i) ?? n
                if end > i {
                    let raw = String(decoding: b[i..<end], as: UTF8.self)
                    let decoded = (name == "title" || name == "textarea") ? HTMLText.decodeEntities(raw) : raw
                    element.append(HTMLNode(kind: .text, text: decoded))
                }
                var e = end
                while e < n, b[e] != 0x3E { e += 1 }
                i = min(e + 1, n); textStart = i
                continue
            }
            stack.append(element)
        }
        flushText(n)
        return root
    }
}
