import Foundation

// OWNER: Stage 6 Worker 2 (Share export). Plain HTML for "Copy as Rich Text": no fonts or colors, so it pastes
// cleanly into Feishu Docs, Word, Pages and mail (headings, bold, links, quotes, lists, tables, pictures).

public enum ShareHTML {
    /// `images[i]` is the `src` (e.g. a `data:image/png;base64,…` URI) of the i-th picture (`ShareMarkdown.visuals`);
    /// a picture without one is left out.
    public static func render(_ markdown: String, images: [Int: String]) -> String {
        var out: [String] = []
        var picture = 0
        for block in MarkdownBlocks.parse(markdown) {
            switch block {
            case .heading(let level, let text):
                let l = max(1, min(level, 6))
                out.append("<h\(l)>\(inline(text))</h\(l)>")
            case .paragraph(let text):
                out.append("<p>\(inline(text))</p>")
            case .list(let ordered, let items):
                let tag = ordered ? "ol" : "ul"
                out.append("<\(tag)>" + items.map { "<li>\(inline($0))</li>" }.joined() + "</\(tag)>")
            case .code(let code):
                out.append("<pre><code>\(escape(code))</code></pre>")
            case .quote(let text):
                out.append("<blockquote>" + text.components(separatedBy: "\n").map { "<p>\(inline($0))</p>" }.joined()
                           + "</blockquote>")
            case .table(let rows):
                guard let head = rows.first else { continue }
                var t = "<table><thead><tr>" + head.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
                for row in rows.dropFirst() { t += "<tr>" + row.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }
                out.append(t + "</tbody></table>")
            case .visual(_, let source):
                guard !source.isEmpty else { continue }
                if let src = images[picture] { out.append("<p><img src=\"\(escape(src))\"></p>") }
                picture += 1
            }
        }
        return "<html><head><meta charset=\"utf-8\"></head><body>\n" + out.joined(separator: "\n") + "\n</body></html>"
    }

    /// Bold, italic, code, strikethrough and links; everything else is escaped text. Line breaks become `<br>`.
    static func inline(_ s: String) -> String {
        guard let attributed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return escape(s).replacingOccurrences(of: "\n", with: "<br>")
        }
        var out = ""
        for run in attributed.runs {
            var html = escape(String(attributed[run.range].characters)).replacingOccurrences(of: "\n", with: "<br>")
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) { html = "<code>\(html)</code>" }
                if intent.contains(.emphasized) { html = "<em>\(html)</em>" }
                if intent.contains(.stronglyEmphasized) { html = "<strong>\(html)</strong>" }
                if intent.contains(.strikethrough) { html = "<s>\(html)</s>" }
            }
            if let url = run.link { html = "<a href=\"\(escape(url.absoluteString))\">\(html)</a>" }
            out += html
        }
        return out
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
