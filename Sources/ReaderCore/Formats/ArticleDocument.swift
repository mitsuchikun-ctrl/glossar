import Foundation

// OWNER: Stage 6 Worker 3 (Web pages).

/// The clean article as one standalone HTML file for layout into PDF pages: book-like CSS, header (title, byline,
/// date, site), the body, and the original address at the end. No scripts, no remote references.
public enum ArticleDocument {
    /// `imageFiles[i]` is the local file name (in the same folder) for `article.images[i]`, or nil if it couldn't be
    /// downloaded; such images are left out.
    public static func html(_ article: Article, source: URL, imageFiles: [String?]) -> String {
        var body = article.contentHTML.replacing(/<img src="glossar-img:(\d+)"([^>]*)>/) { match -> String in
            guard let i = Int(match.output.1), i < imageFiles.count, let file = imageFiles[i] else { return "" }
            return "<img src=\"\(HTMLText.escape(file))\"\(match.output.2)>"
        }
        // Figures or paragraphs left empty by dropped images.
        body = body.replacing(/<(figure|p|div)>\s*<\/\1>/, with: "")

        var meta: [String] = []
        if let byline = article.byline { meta.append(HTMLText.escape(byline)) }
        if let date = article.published { meta.append(HTMLText.escape(date)) }
        if let site = article.siteName, site != article.byline { meta.append(HTMLText.escape(site)) }
        let host = source.host() ?? source.absoluteString
        let lang = article.text.unicodeScalars.prefix(400).contains(where: HTMLText.isCJK) ? "zh" : "en"
        return """
        <!DOCTYPE html>
        <html lang="\(lang)"><head><meta charset="utf-8"><title>\(HTMLText.escape(article.title))</title>
        <style>\(css)</style></head>
        <body><article>
        <header class="g-head"><h1>\(HTMLText.escape(article.title))</h1>
        \(meta.isEmpty ? "" : "<p class=\"g-meta\">\(meta.joined(separator: " · "))</p>")
        </header>
        \(body)
        <p class="g-source">\(HTMLText.escape(host)) — <a href="\(HTMLText.escape(source.absoluteString))">\(HTMLText.escape(source.absoluteString))</a></p>
        </article></body></html>
        """
    }

    public static let css = """
    :root { color-scheme: light only; }
    html, body { background: #fff; color: #111; }
    body { margin: 0; padding: 0; font-family: ui-serif, "Songti SC", "Times New Roman", serif; font-size: 12pt;
           line-height: 1.6; -webkit-text-size-adjust: none; text-rendering: optimizeLegibility; }
    :lang(zh) body, html[lang="zh"] body { font-family: "PingFang SC", "Songti SC", ui-serif, serif; line-height: 1.75; }
    article { max-width: 34em; margin: 0 auto; }
    h1, .g-head h1 { font-size: 21pt; line-height: 1.25; margin: 0 0 6pt; font-weight: 700; }
    .g-meta { color: #555; font-size: 9.5pt; margin: 0 0 18pt; font-family: -apple-system, "PingFang SC", sans-serif; }
    h2 { font-size: 15pt; margin: 18pt 0 6pt; line-height: 1.3; }
    h3 { font-size: 13pt; margin: 14pt 0 4pt; line-height: 1.3; }
    h4, h5, h6 { font-size: 12pt; margin: 12pt 0 4pt; }
    h2, h3, h4, h5, h6 { break-after: avoid; }
    p { margin: 0 0 9pt; orphans: 2; widows: 2; }
    div { margin: 0; }
    img { display: block; max-width: 100%; max-height: 640pt; height: auto; margin: 10pt auto; object-fit: contain;
          break-inside: avoid; }
    figure { margin: 12pt 0; break-inside: avoid; }
    figcaption { color: #555; font-size: 9.5pt; text-align: center; font-family: -apple-system, "PingFang SC", sans-serif; }
    blockquote { margin: 10pt 0; padding: 0 0 0 12pt; border-left: 2pt solid #ccc; color: #333; }
    pre { white-space: pre-wrap; word-wrap: break-word; font-size: 9.5pt; background: #f5f5f5; padding: 8pt;
          break-inside: avoid; }
    code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
    table { border-collapse: collapse; margin: 10pt 0; font-size: 9.5pt; max-width: 100%; }
    th, td { border: 0; padding: 0; vertical-align: top; text-align: left; }
    table.g-data th, table.g-data td { border: 0.5pt solid #bbb; padding: 3pt 5pt; }
    table.g-data th { background: #f2f2f2; }
    tr { break-inside: avoid; }
    ul, ol { margin: 0 0 9pt; padding-left: 20pt; }
    li { margin: 0 0 3pt; }
    hr { border: 0; border-top: 0.5pt solid #ccc; margin: 14pt 0; }
    a { color: inherit; text-decoration: none; }
    .g-source { margin-top: 24pt; padding-top: 6pt; border-top: 0.5pt solid #ccc; color: #666; font-size: 8.5pt;
                font-family: -apple-system, "PingFang SC", sans-serif; word-break: break-all; }
    """
}

/// Text encoding of a downloaded page: BOM, then the HTTP header, then `<meta charset>`, then UTF-8 if it is
/// valid, else GB18030 (most common non-UTF-8 encoding of Chinese pages), else Windows-1252.
public enum ArticleCharset {
    public static func decode(_ data: Data, contentType: String?) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) { return String(data: data, encoding: .utf16LittleEndian) ?? "" }
        if data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16BigEndian) ?? "" }
        let declared = contentType.flatMap(charset(inContentType:)) ?? metaCharset(data)
        if let declared, let encoding = encoding(named: declared), let text = String(data: data, encoding: encoding) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: encoding(named: "gb18030")!) { return text }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    static func charset(inContentType value: String) -> String? {
        guard let m = value.firstMatch(of: /(?i)charset\s*=\s*["']?([A-Za-z0-9_\-:.]+)/) else { return nil }
        return String(m.output.1)
    }

    static func metaCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if let m = head.firstMatch(of: /(?i)<meta[^>]+charset\s*=\s*["']?([A-Za-z0-9_\-:.]+)/) { return String(m.output.1) }
        return nil
    }

    static func encoding(named name: String) -> String.Encoding? {
        var n = name.lowercased()
        if ["gb2312", "gbk", "x-gbk", "cp936", "gb_2312-80"].contains(n) { n = "gb18030" }  // GB18030 is a superset
        if n == "utf8" { n = "utf-8" }
        if ["iso-8859-1", "latin1", "us-ascii", "ascii"].contains(n) { n = "windows-1252" }  // what browsers do
        let cf = CFStringConvertIANACharSetNameToEncoding(n as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}
