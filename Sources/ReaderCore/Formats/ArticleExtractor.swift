import Foundation

// OWNER: Stage 6 Worker 3 (Web pages).

/// The readable part of a web page (IDEAS §7): like Safari Reader, only the article stays.
public struct Article: Sendable, Equatable {
    public var title: String
    public var byline: String?
    /// As the page wrote it (e.g. "2026-12-01" or "2026年12月1日").
    public var published: String?
    public var siteName: String?
    /// Clean HTML of the article body: a small whitelist of tags, no scripts, styles or event handlers. Images are
    /// `<img src="glossar-img:N">` where N indexes `images`.
    public var contentHTML: String
    /// Absolute image addresses in reading order (http, https or file).
    public var images: [URL]
    /// Section headings in order (for the PDF outline).
    public var headings: [String]
    /// The article text, whitespace collapsed (for tests and the login heuristic).
    public var text: String
    /// The page looks like a login wall or paywall: tiny article next to a sign-in form.
    public var needsLogin: Bool
}

extension Article {
    /// Non-space characters of the text, CJK counted double (about one word each).
    public var textWeight: Int { HTMLText.weight(text) }
}

public enum ArticleExtractor {
    public static let imageScheme = "glossar-img:"

    /// Finds the article in a page. `baseURL` is where the page came from (after redirects); relative links and
    /// image addresses are resolved against it (or the page's `<base href>`).
    public static func extract(html: String, baseURL: URL) -> Article {
        let root = HTMLParser.parse(html)
        let base = root.first { $0.tag == "base" }.flatMap { $0.attr("href") }.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL } ?? baseURL
        let meta = Metadata(root: root, html: html)
        let loginHints = LoginHints(root: root)

        prune(root)
        let content = mainContent(root)
        clean(content, title: meta.title)

        var writer = Writer(base: base)
        let body = writer.write(children: content)
        var title = meta.title
        if title.isEmpty { title = writer.headings.first ?? base.host() ?? "Web Page" }
        let text = HTMLText.collapse(writer.plain)
        return Article(title: title, byline: meta.byline, published: meta.published, siteName: meta.siteName,
                       contentHTML: body, images: writer.images, headings: writer.headings, text: text,
                       needsLogin: loginHints.looksLikeWall(articleWeight: HTMLText.weight(text)))
    }

    // MARK: - Removing clutter

    private static let dropTags: Set<String> = [
        "script", "style", "noscript", "template", "iframe", "frame", "frameset", "object", "embed", "applet", "link",
        "meta", "form", "button", "input", "select", "textarea", "nav", "footer", "aside", "dialog", "svg", "canvas",
        "audio", "video", "map", "head", "label", "menu",
    ]
    private static let unlikely = Pattern(#"-ad-|\bads?\b|advert|ai2html|banner|breadcrumb|combx|comment|community|cookie|consent|cover-wrap|disqus|extra|footer|gdpr|\bheader\b|legends|menu|navbar|related|remark|replies|rss|shoutbox|sidebar|skyscraper|social|sponsor|supplemental|ad-break|agegate|pagination|pager|popup|modal|newsletter|subscribe|signup|share|promo|recommend|toolbar|qr_code|reward|copyright|tags?-list|editsection|noprint|hatnote|navbox"#)
    private static let maybeContent = Pattern(#"and|article|body|column|content|main|shadow|post|entry|story|rich_media"#)
    private static let positive = Pattern(#"article|body|content|entry|hentry|h-entry|main|page|pagination|post|text|blog|story|rich_media_content|js_content"#)
    private static let negative = Pattern(#"-ad-|hidden|^hid$| hid$| hid |^hid |banner|combx|comment|com-|contact|foot|footer|footnote|gdpr|masthead|media|meta|outbrain|promo|related|scroll|share|shoutbox|sidebar|skyscraper|sponsor|shopping|tags|tool|widget|cookie|recommend|byline|author"#)
    private static let hiddenStyle = Pattern(#"display\s*:\s*none"#)
    private static let badRoles: Set<String> = ["menu", "menubar", "complementary", "navigation", "alert", "alertdialog",
                                                "dialog", "banner", "contentinfo", "search"]

    private static func prune(_ root: HTMLNode) {
        func walk(_ node: HTMLNode) {
            for child in node.children where child.kind == .element {
                if shouldDrop(child) { child.remove() } else { walk(child) }
            }
        }
        walk(root)
    }

    private static func shouldDrop(_ node: HTMLNode) -> Bool {
        if dropTags.contains(node.tag) { return true }
        // Image maps are site navigation (the image of buttons and its <map>).
        if node.tag == "area" || node.tag == "img" && (node.attr("usemap") != nil || node.attr("ismap") != nil) { return true }
        if node.attr("hidden") != nil || node.attr("aria-hidden") == "true" { return true }
        if let role = node.attr("role")?.lowercased(), badRoles.contains(role) { return true }
        let id = node.attr("id") ?? ""
        if id == "js_content" || id == "activity-name" { return false }  // WeChat article body, hidden until scripts run
        if let style = node.attr("style"), hiddenStyle.matches(style) { return true }
        guard node.tag != "body", node.tag != "html", node.tag != "article", node.tag != "main" else { return false }
        let ci = node.classAndID
        guard !ci.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        // Inside a table only menu-like cells go (layout tables hold whole pages; data cells may have odd classes).
        guard unlikely.matches(ci), !maybeContent.matches(ci), node.tag != "a",
              !node.hasAncestor("table") || linkDensity(node) > 0.5 else { return false }
        // A page-wide wrapper with an unlucky class ("site has-sidebar"): keep it when it holds the article.
        if node.first(where: { $0.tag == "article" || $0.tag == "main" || $0.attr("id") == "js_content" }) != nil { return false }
        return node.descendants(["p"]).count < 8
    }

    // MARK: - Finding the article

    /// Known article containers win outright; otherwise paragraphs vote for their ancestors (Readability-style).
    private static func mainContent(_ root: HTMLNode) -> HTMLNode {
        if let wechat = root.first(where: { $0.attr("id") == "js_content" }), HTMLText.weight(wechat.textContent) > 50 {
            return wechat
        }
        if let body = root.first(where: { $0.attr("itemprop") == "articleBody" }), HTMLText.weight(body.textContent) > 400 {
            return body
        }

        var scores: [ObjectIdentifier: Double] = [:]
        var candidates: [HTMLNode] = []
        func initialScore(_ node: HTMLNode) -> Double {
            var s: Double
            switch node.tag {
            case "div", "article", "section", "main": s = 5
            case "pre", "td", "blockquote": s = 3
            case "address", "ol", "ul", "dl", "dd", "dt", "li", "form": s = -3
            case "h1", "h2", "h3", "h4", "h5", "h6", "th": s = -5
            default: s = 0
            }
            if node.tag == "article" || node.tag == "main" { s += 10 }
            return s + classWeight(node)
        }
        for node in root.descendants(["p", "pre", "td", "div", "section", "blockquote", "li"]) {
            // A div counts as a paragraph only when it holds text directly (common on Chinese sites and WeChat).
            if ["div", "section", "li"].contains(node.tag) {
                let direct = node.children.filter { $0.kind == .text }.map(\.text).joined()
                guard HTMLText.weight(direct) >= 25 else { continue }
            }
            let text = node.innerText
            let weight = HTMLText.weight(text)
            guard weight >= 25 else { continue }
            var score = 1.0 + Double(HTMLText.commaCount(text)) + min(Double(weight) / 100, 3)
            if node.tag == "li" { score *= 0.5 }
            var level = 0
            var ancestor = node.parent
            while let a = ancestor, a.kind == .element, level < 5 {
                let key = ObjectIdentifier(a)
                if scores[key] == nil { scores[key] = initialScore(a); candidates.append(a) }
                let divider: Double = level == 0 ? 1 : level == 1 ? 2 : Double(level * 3)
                scores[key, default: 0] += score / divider
                ancestor = a.parent
                level += 1
            }
            score = 0
        }
        guard !candidates.isEmpty else {
            return root.first { $0.tag == "article" } ?? root.first { $0.tag == "body" } ?? root
        }
        for c in candidates { scores[ObjectIdentifier(c)]! *= 1 - linkDensity(c) }
        let ranked = candidates.sorted { scores[ObjectIdentifier($0)]! > scores[ObjectIdentifier($1)]! }
        var top = ranked[0]
        let topScore = scores[ObjectIdentifier(top)]!

        // Several strong candidates under one ancestor: the article is split into blocks; take the ancestor.
        let strong = ranked.prefix(5).dropFirst().filter { scores[ObjectIdentifier($0)]! >= topScore * 0.75 }
        if strong.count >= 2 {
            var ancestor = top.parent
            while let a = ancestor, a.kind == .element, a.tag != "body" {
                if strong.filter({ isAncestor(a, of: $0) }).count >= 2 { top = a; break }
                ancestor = a.parent
            }
        }

        // Siblings that look like more of the article (a lead paragraph, a second content block).
        guard let parent = top.parent, parent.kind == .element || parent.kind == .root else { return top }
        let threshold = max(10, topScore * 0.2)
        var keep: [HTMLNode] = []
        for sibling in parent.children {
            if sibling === top { keep.append(sibling); continue }
            guard sibling.kind == .element else { continue }
            let s = scores[ObjectIdentifier(sibling)].map { $0 + (sibling.classAndID == top.classAndID && !top.classAndID.trimmingCharacters(in: .whitespaces).isEmpty ? topScore * 0.2 : 0) }
            if let s, s >= threshold { keep.append(sibling); continue }
            if sibling.tag == "p" {
                let text = sibling.innerText
                let density = linkDensity(sibling)
                let weight = HTMLText.weight(text)
                if weight > 80 && density < 0.25 || weight > 0 && weight <= 80 && density == 0 && text.range(of: #"[.。!?！？]$"#, options: .regularExpression) != nil {
                    keep.append(sibling)
                }
            }
        }
        guard keep.count > 1 else { return top }
        let wrapper = HTMLNode(kind: .element, tag: "div")
        for node in keep { node.remove(); wrapper.append(node) }
        return wrapper
    }

    private static func isAncestor(_ a: HTMLNode, of node: HTMLNode) -> Bool {
        var p = node.parent
        while let n = p { if n === a { return true }; p = n.parent }
        return false
    }

    private static func classWeight(_ node: HTMLNode) -> Double {
        var w = 0.0
        for value in [node.attr("class"), node.attr("id")] {
            guard let value, !value.isEmpty else { continue }
            if negative.matches(value) { w -= 25 }
            if positive.matches(value) { w += 25 }
        }
        return w
    }

    /// Share of the text that is link text (0…1).
    static func linkDensity(_ node: HTMLNode) -> Double {
        let total = HTMLText.weight(node.textContent)
        guard total > 0 else { return 0 }
        let links = node.descendants(["a"]).reduce(0) { $0 + HTMLText.weight($1.textContent) }
        return min(1, Double(links) / Double(total))
    }

    // MARK: - Cleaning the article

    private static func clean(_ content: HTMLNode, title: String) {
        dropDecorativeImages(content, title: title)
        unwrapLayoutTables(content)
        // Lists, tables and divs that are mostly links or have little text: menus, "read more", share rows.
        for node in content.descendants(["div", "section", "ul", "ol", "table", "dl", "p", "header"]).reversed() {
            guard node.parent != nil else { continue }
            let text = node.innerText
            let weight = HTMLText.weight(text)
            let images = node.descendants(["img"]).count
            let density = linkDensity(node)
            if node.tag == "header", node.descendants(["h1"]).isEmpty, density > 0.3 { node.remove(); continue }
            if classWeight(node) < 0, weight < 300, !node.classAndID.contains("rich_media") { node.remove(); continue }
            if node.tag == "table" { continue }  // data tables: keep
            if weight == 0 && images == 0 && node.descendants(["hr", "br"]).isEmpty { node.remove(); continue }
            if density > 0.5 && weight < 400 && images == 0 { node.remove(); continue }
            if (node.tag == "ul" || node.tag == "ol"), density > 0.6 { node.remove(); continue }
        }
        // The title is shown above the article; drop the article's own copy of it.
        let squeezedTitle = title.filter { !$0.isWhitespace }
        for h in content.descendants(["h1", "h2"]) where !squeezedTitle.isEmpty {
            let t = h.innerText.filter { !$0.isWhitespace }
            if !t.isEmpty, t == squeezedTitle || (squeezedTitle.hasPrefix(t) && t.count > 6) { h.remove() }
        }
    }

    // MARK: - Decorative images and layout tables

    private static let decorativeImage = Pattern(#"logo|banner|masthead|sprite|spacer|site-?header|avatar|icon|badge|trans_?1x1|blank\.gif"#)
    private static let imageFile = Pattern(#"\.(jpe?g|png|gif|webp|avif|heic|tiff?|bmp)(\?|#|$)"#)

    /// Site chrome drawn as images: nav buttons (images that are links to other pages), banners and logos, spacers,
    /// narrow column art, and a picture of the title. Figures (a caption, or inside <figure>) always stay.
    private static func dropDecorativeImages(_ content: HTMLNode, title: String) {
        let squeezedTitle = title.filter { !$0.isWhitespace }.lowercased()
        for img in content.descendants(["img"]).reversed() where img.parent != nil {
            if isFigure(img) { continue }
            if isDecorative(img, squeezedTitle: squeezedTitle) {
                // A link that held only this image goes with it.
                var target = img
                if img.parent?.tag == "picture", let p = img.parent { target = p }
                if let a = target.parent, a.tag == "a", HTMLText.weight(a.textContent) == 0, a.descendants(["img"]).count <= 1 { target = a }
                target.remove()
            }
        }
    }

    private static func isFigure(_ img: HTMLNode) -> Bool {
        var p = img.parent
        var level = 0
        while let n = p, level < 4 {
            if n.tag == "figure" { return true }
            if (n.attr("class") ?? "").lowercased().contains("caption") { return true }
            if n.children.contains(where: { $0.tag == "figcaption" }) { return true }
            p = n.parent
            level += 1
        }
        return false
    }

    private static func isDecorative(_ img: HTMLNode, squeezedTitle: String) -> Bool {
        if img.attr("usemap") != nil || img.attr("ismap") != nil { return true }
        let w = img.attr("width").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let h = img.attr("height").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if let w, w > 0, w < 32 { return true }
        if let h, h > 0, h < 32 { return true }
        if let w, let h, w > 0, h > 0 {
            if h < 100 && w >= 4 * h { return true }  // banner strip, title graphic, button
            if w < 100 && h >= 3 * w { return true }  // narrow nav column
        }
        let alt = (img.attr("alt") ?? "").filter { !$0.isWhitespace }.lowercased()
        if !alt.isEmpty, !squeezedTitle.isEmpty, alt == squeezedTitle { return true }  // the title as a picture
        let src = (img.attr("src") ?? "").split(separator: "/").last.map(String.init) ?? ""
        if decorativeImage.matches(img.classAndID + " " + alt + " " + src) { return true }
        // An image that is a link to another page (not to a bigger copy of itself): a nav button or teaser.
        var p = img.parent
        var level = 0
        while let n = p, level < 3 {
            if n.tag == "a" {
                guard let href = n.attr("href")?.trimmingCharacters(in: .whitespaces), !href.isEmpty, !href.hasPrefix("#") else { break }
                if HTMLText.weight(n.textContent) == 0, !imageFile.matches(href) { return true }
                break
            }
            p = n.parent
            level += 1
        }
        return false
    }

    /// Tables used to lay out the page (one row, one column, nested tables, cells holding paragraphs of text)
    /// become plain blocks; real data tables stay and are marked `g-data` for the bordered style.
    private static func unwrapLayoutTables(_ content: HTMLNode) {
        var tables = content.descendants(["table"])
        if content.tag == "table" { tables.insert(content, at: 0) }
        for table in tables.reversed() where isLayoutTable(table) {
            for part in ownParts(of: table).reversed() {
                if part.tag == "td" || part.tag == "th" { retag(part, as: "div") } else { part.unwrap() }
            }
            if table === content { continue }
            retag(table, as: "div")
        }
        // Rows and cells when the content node itself is a layout row or cell.
        if ["tr", "tbody", "thead", "tfoot", "td", "th"].contains(content.tag) {
            for part in ownParts(of: content).reversed() {
                if part.tag == "td" || part.tag == "th" { retag(part, as: "div") } else { part.unwrap() }
            }
        }
    }

    /// Rows, sections and cells of this table, not of tables nested in it.
    private static func ownParts(of table: HTMLNode) -> [HTMLNode] {
        var out: [HTMLNode] = []
        func walk(_ node: HTMLNode) {
            for child in node.children where child.kind == .element {
                if child.tag == "table" { continue }
                if ["tbody", "thead", "tfoot", "tr", "td", "th", "caption"].contains(child.tag) { out.append(child) }
                if ["tbody", "thead", "tfoot", "tr"].contains(child.tag) { walk(child) }
            }
        }
        walk(table)
        return out
    }

    static func isLayoutTable(_ table: HTMLNode) -> Bool {
        if let role = table.attr("role")?.lowercased(), role == "presentation" || role == "none" { return true }
        if !table.descendants(["table"]).isEmpty { return true }
        let parts = ownParts(of: table)
        let cells = parts.filter { $0.tag == "td" || $0.tag == "th" }
        let rows = parts.filter { $0.tag == "tr" }
        if cells.isEmpty { return true }
        if cells.contains(where: { HTMLText.weight($0.textContent) > 400 }) { return true }
        if cells.contains(where: { !$0.descendants(["p", "div", "h1", "h2", "h3", "ul", "ol", "blockquote"]).isEmpty && HTMLText.weight($0.textContent) > 150 }) { return true }
        if parts.contains(where: { $0.tag == "th" || $0.tag == "thead" || $0.tag == "caption" }) { return false }
        let columns = rows.map { $0.children.filter { $0.tag == "td" || $0.tag == "th" }.count }.max() ?? 0
        return rows.count <= 1 || columns <= 1
    }

    /// Replaces an element by a new one with another tag, keeping its children.
    private static func retag(_ node: HTMLNode, as tag: String) {
        guard let parent = node.parent, let i = parent.children.firstIndex(where: { $0 === node }) else { return }
        let replacement = HTMLNode(kind: .element, tag: tag)
        for child in node.children { replacement.append(child) }
        node.children = []
        replacement.parent = parent
        parent.children[i] = replacement
        node.parent = nil
    }

    // MARK: - Metadata

    struct Metadata {
        var title = ""
        var byline: String?
        var published: String?
        var siteName: String?

        init(root: HTMLNode, html: String) {
            var metas: [String: String] = [:]
            for m in root.descendants(["meta"]) {
                guard let key = (m.attr("property") ?? m.attr("name") ?? m.attr("itemprop"))?.lowercased(),
                      let value = m.attr("content")?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
                else { continue }
                if metas[key] == nil { metas[key] = HTMLText.collapse(value) }
            }
            let wechatTitle = root.first { $0.attr("id") == "activity-name" }?.innerText
            let h1 = root.descendants(["h1"]).first?.innerText
            let docTitle = root.first { $0.tag == "title" }?.innerText
            var t = wechatTitle ?? metas["og:title"] ?? metas["twitter:title"] ?? metas["title"] ?? docTitle ?? h1 ?? ""
            // "Story title | Site name" → "Story title", when the h1 agrees or the tail looks like a site name.
            if t == docTitle, let h1, !h1.isEmpty, t.contains(h1) { t = h1 }
            else if t == docTitle {
                for sep in [" | ", " - ", " — ", " – ", "_", " :: ", " · "] {
                    if let r = t.range(of: sep, options: .backwards) {
                        let head = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                        if HTMLText.weight(head) >= 8 { t = head }
                        break
                    }
                }
            }
            title = HTMLText.collapse(t)

            let wechatAccount = root.first { $0.attr("id") == "js_name" }?.innerText
            let authorNode = root.first { node in
                node.attr("rel") == "author" || node.attr("itemprop") == "author"
                    || (node.attr("class") ?? "").lowercased().split(separator: " ").contains { $0 == "byline" || $0 == "author" || $0 == "byline-name" }
            }?.innerText
            var by = metas["author"] ?? metas["article:author"] ?? metas["byl"] ?? authorNode ?? wechatAccount
            if let b = by, b.hasPrefix("http") { by = authorNode ?? wechatAccount }
            if let b = by, HTMLText.weight(b) > 0, b.count < 120 { byline = b }

            var date = metas["article:published_time"] ?? metas["og:published_time"] ?? metas["datepublished"]
                ?? metas["pubdate"] ?? metas["publishdate"] ?? metas["date"]
                ?? root.first { $0.tag == "time" }.flatMap { $0.attr("datetime") ?? $0.innerText }
            if date == nil, let wechat = root.first(where: { $0.attr("id") == "publish_time" })?.innerText, !wechat.isEmpty {
                date = wechat
            }
            if date == nil, let match = html.firstMatch(of: /var\s+ct\s*=\s*"(\d{9,11})"/), let seconds = Double(match.output.1) {
                // WeChat writes the publish time into a script variable; the page fills it in with JavaScript.
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = TimeZone(identifier: "Asia/Shanghai")
                f.dateFormat = "yyyy-MM-dd HH:mm"
                date = f.string(from: Date(timeIntervalSince1970: seconds))
            }
            if let d = date {
                // ISO timestamps → the date part.
                if let m = d.firstMatch(of: /^(\d{4}-\d{2}-\d{2})T/) { published = String(m.output.1) } else { published = d }
            }
            siteName = metas["og:site_name"] ?? metas["application-name"]
        }
    }

    // MARK: - Login / paywall heuristic

    struct LoginHints {
        var passwordField = false
        var loginWords = false

        init(root: HTMLNode) {
            for input in root.descendants(["input"]) where input.attr("type")?.lowercased() == "password" { passwordField = true }
            let words = ["sign in to", "log in to", "login to", "subscribe to continue", "subscribe to read", "subscribers only",
                         "create a free account", "登录后", "请登录", "登录查看", "扫码登录", "订阅后", "会员专享", "付费阅读"]
            let all = root.textContent.lowercased()
            loginWords = words.contains { all.contains($0) }
            for form in root.descendants(["form"]) {
                let action = (form.attr("action") ?? "").lowercased() + " " + form.classAndID
                if ["login", "signin", "sign-in", "passport", "auth"].contains(where: { action.contains($0) }) { loginWords = true }
            }
        }

        func looksLikeWall(articleWeight: Int) -> Bool {
            articleWeight < 600 && (passwordField || loginWords)
        }
    }

    // MARK: - Writing clean HTML

    struct Writer {
        let base: URL
        var images: [URL] = []
        var headings: [String] = []
        var plain = ""
        private var seenImages: [URL: Int] = [:]

        init(base: URL) { self.base = base }

        private static let keep: Set<String> = [
            "p", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "dl", "dt", "dd", "blockquote", "pre", "code", "em", "i",
            "strong", "b", "u", "s", "del", "ins", "sub", "sup", "small", "mark", "br", "hr", "figure", "figcaption",
            "table", "thead", "tbody", "tfoot", "tr", "th", "td", "caption", "q", "cite", "abbr", "kbd", "var", "samp",
        ]
        private static let blocks: Set<String> = ["div", "section", "article", "main", "center", "header", "details", "summary"]

        mutating func write(children node: HTMLNode) -> String {
            var out = ""
            for child in node.children { write(child, into: &out) }
            return Self.tidySpacing(out)
        }

        /// Sites that space paragraphs with stacks of `<br>` (or leave empty wrappers after cleaning) would show
        /// large blank gaps: at most two line breaks in a row, none at the start/end of a block, no empty blocks.
        static func tidySpacing(_ html: String) -> String {
            var s = html
            let rules: [(String, String)] = [
                (#"(?:<br>\s*){3,}"#, "<br><br>"),
                (#"(<(?:div|p|td|li|blockquote)>)\s*(?:<br>\s*)+"#, "$1"),
                (#"(?:<br>\s*)+(</(?:div|p|td|li|blockquote)>)"#, "$1"),
                (#"<(div|p)>\s*</\1>"#, ""),
            ]
            for _ in 0..<3 {
                for (pattern, template) in rules {
                    s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
                }
            }
            return s
        }

        private mutating func write(_ node: HTMLNode, into out: inout String) {
            switch node.kind {
            case .root:
                for child in node.children { write(child, into: &out) }
            case .text:
                guard !node.text.isEmpty else { return }
                out += HTMLText.escape(node.text)
                plain += node.text
            case .element:
                let tag = node.tag
                if tag == "img" { writeImage(node, into: &out); return }
                if tag == "picture" {
                    if let img = node.descendants(["img"]).first { writeImage(img, into: &out) }
                    return
                }
                if tag == "h1" { writeElement(node, as: "h2", into: &out); return }
                if tag == "a" {
                    let href = node.attr("href").flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL }
                    if let href, ["http", "https"].contains(href.scheme?.lowercased() ?? "") {
                        out += "<a href=\"\(HTMLText.escape(href.absoluteString))\">"
                        for child in node.children { write(child, into: &out) }
                        out += "</a>"
                    } else {
                        for child in node.children { write(child, into: &out) }
                    }
                    return
                }
                if tag == "table" { writeElement(node, as: tag, attrs: " class=\"g-data\"", into: &out); return }
                if Self.keep.contains(tag) { writeElement(node, as: tag, into: &out); return }
                if Self.blocks.contains(tag) {
                    out += "<div>"
                    for child in node.children { write(child, into: &out) }
                    out += "</div>"
                    plain += "\n"
                    return
                }
                for child in node.children { write(child, into: &out) }  // span, font, unknown: keep the text
            }
        }

        private mutating func writeElement(_ node: HTMLNode, as tag: String, attrs extra: String = "", into out: inout String) {
            if HTMLParser.voidTags.contains(tag) { out += "<\(tag)>"; if tag == "br" { plain += "\n" }; return }
            var attrs = extra
            if tag == "td" || tag == "th" {
                for a in ["colspan", "rowspan"] { if let v = node.attr(a), let n = Int(v), n > 1, n < 100 { attrs += " \(a)=\"\(n)\"" } }
            }
            if ["h2", "h3"].contains(tag) {
                let t = node.innerText
                if !t.isEmpty, t.count < 200 { headings.append(t) }
            }
            out += "<\(tag)\(attrs)>"
            for child in node.children { write(child, into: &out) }
            out += "</\(tag)>"
            plain += "\n"
        }

        private mutating func writeImage(_ node: HTMLNode, into out: inout String) {
            guard let url = Self.imageURL(node, base: base) else { return }
            for dim in ["width", "height"] {
                if let v = node.attr(dim), let n = Int(v), n > 0, n < 24 { return }  // tracking pixels, icons
            }
            let index: Int
            if let i = seenImages[url] { index = i } else {
                guard images.count < WebLimits.maxImages else { return }
                index = images.count
                images.append(url)
                seenImages[url] = index
            }
            let alt = node.attr("alt").map { " alt=\"\(HTMLText.escape($0))\"" } ?? ""
            out += "<img src=\"\(ArticleExtractor.imageScheme)\(index)\"\(alt)>"
        }

        /// Lazy-loading sites keep the real address in data-src and friends; WeChat uses data-src.
        static func imageURL(_ node: HTMLNode, base: URL) -> URL? {
            var candidates = ["data-src", "data-original", "data-lazy-src", "data-actualsrc", "data-url", "src"].compactMap { node.attr($0) }
            if let srcset = node.attr("srcset") ?? node.attr("data-srcset") {
                // Largest candidate of a srcset.
                let best = srcset.split(separator: ",").compactMap { part -> (String, Double)? in
                    let bits = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
                    guard let first = bits.first else { return nil }
                    let size = bits.dropFirst().first.flatMap { Double($0.dropLast()) } ?? 1
                    return (String(first), size)
                }.max { $0.1 < $1.1 }
                if let best { candidates.insert(best.0, at: candidates.count - 1) }
            }
            for raw in candidates {
                let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty, !s.hasPrefix("data:image/gif"), !s.hasPrefix("data:image/svg") else { continue }
                guard let url = URL(string: s, relativeTo: base)?.absoluteURL else {
                    if let escaped = s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
                       let url = URL(string: escaped, relativeTo: base)?.absoluteURL, ["http", "https"].contains(url.scheme ?? "") { return url }
                    continue
                }
                switch url.scheme?.lowercased() {
                case "http", "https": return url
                case "file": if base.isFileURL { return url }
                case "data": if s.count < 2_000_000 { return url }
                default: continue
                }
            }
            return nil
        }
    }
}

/// A case-insensitive regular expression (NSRegularExpression is Sendable, so it can be a static constant).
struct Pattern: Sendable {
    let regex: NSRegularExpression
    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
    func matches(_ s: String) -> Bool { regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
}

/// Caps for one page download (C7, IDEAS §7).
public enum WebLimits {
    public static let maxHTMLBytes = 20 * 1024 * 1024
    public static let maxImageBytes = 10 * 1024 * 1024
    public static let maxTotalImageBytes = 80 * 1024 * 1024
    public static let maxImages = 80
    public static let maxPDFBytes = 150 * 1024 * 1024
}
