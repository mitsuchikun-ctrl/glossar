import Foundation

/// Makes model-written SVG safe to draw: no scripts, no event handlers, no external references,
/// no `<foreignObject>` (embedded HTML), no DOCTYPE/entities. The app draws the result with `NSImage`,
/// which never runs scripts or loads anything, so this is a second lock on the same door.
public enum SVGSanitizer {
    /// The cleaned SVG text, or nil when the text is not a single `<svg>…</svg>` document.
    public static func sanitize(_ source: String) -> String? {
        var s = source.trimmingCharacters(in: .whitespacesAndNewlines)
        s = replace(s, #"<\?xml[^>]*\?>"#, "")
        s = replace(s, #"<!DOCTYPE[^>\[]*(\[[^\]]*\])?[^>]*>"#, "")
        s = replace(s, #"<!--[\s\S]*?-->"#, "")
        for tag in ["script", "foreignObject", "iframe", "object", "embed", "style", "animate", "set", "animateTransform", "animateMotion"] {
            s = replace(s, "<\(tag)\\b[\\s\\S]*?</\(tag)\\s*>", "")
            s = replace(s, "<\(tag)\\b[^>]*/?>", "")
        }
        // Event handler attributes: onclick="…", onload='…', onx=value.
        s = replace(s, #"\s+on[a-zA-Z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, "")
        // Any href / src that is not a same-document reference ("#id").
        s = replaceMatches(s, #"\s+((?:xlink:)?href|src)\s*=\s*("([^"]*)"|'([^']*)')"#) { groups in
            let value = (groups[3].isEmpty ? groups[4] : groups[3]).trimmingCharacters(in: .whitespaces)
            return value.hasPrefix("#") ? nil : ""
        }
        // url(...) that points outside the document.
        s = replaceMatches(s, #"url\(\s*['"]?([^)'"]*)['"]?\s*\)"#) { groups in
            groups[1].trimmingCharacters(in: .whitespaces).hasPrefix("#") ? nil : "none"
        }
        s = replace(s, #"javascript:"#, "")
        let lower = s.lowercased()
        guard lower.hasPrefix("<svg"), lower.hasSuffix("</svg>"), lower.components(separatedBy: "<svg").count == 2 else { return nil }
        return s
    }

    /// The drawing's own size from `viewBox` (or width/height), for the aspect ratio. Nil when unknown.
    public static func intrinsicSize(_ svg: String) -> (width: Double, height: Double)? {
        func attr(_ name: String) -> String? {
            guard let m = svg.range(of: "<svg[^>]*>", options: .regularExpression) else { return nil }
            let tag = String(svg[m])
            guard let r = tag.range(of: "\\s\(name)\\s*=\\s*[\"']([^\"']*)[\"']", options: .regularExpression) else { return nil }
            return String(tag[r]).split(whereSeparator: { "\"'".contains($0) }).dropFirst().first.map(String.init)
        }
        if let vb = attr("viewBox") {
            let n = vb.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) }
            if n.count == 4, n[2] > 0, n[3] > 0 { return (n[2], n[3]) }
        }
        func length(_ v: String?) -> Double? { v.flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "pxPX "))) } }
        if let w = length(attr("width")), let h = length(attr("height")), w > 0, h > 0 { return (w, h) }
        return nil
    }

    private static func replace(_ s: String, _ pattern: String, _ with: String) -> String {
        s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
    }

    private static func replaceMatches(_ s: String, _ pattern: String, _ transform: ([String]) -> String?) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            out += transform(groups) ?? groups[0]
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}
