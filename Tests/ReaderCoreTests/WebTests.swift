import Foundation
import Testing
@testable import ReaderCore

// OWNER: Stage 6 Worker 3 (Web pages). Fixtures only, no network.

private func page(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures/web"))
    return ArticleCharset.decode(try Data(contentsOf: url), contentType: nil)
}

@Suite struct ArticleExtractionTests {
    @Test func englishBlogKeepsArticleDropsClutter() throws {
        let a = ArticleExtractor.extract(html: try page("english_blog"), baseURL: URL(string: "https://quietdesk.example/posts/slow-reading")!)
        #expect(a.title == "Why Slow Reading Still Matters")
        #expect(a.byline == "Jane Marlow")
        #expect(a.published == "2026-11-28")
        #expect(a.siteName == "The Quiet Desk")
        #expect(a.text.contains("Most of what we read today is skimmed"))
        #expect(a.text.contains("remember far more a week later"))
        #expect(a.headings == ["A simple practice", "What the research says"])
        // Relative image resolved; tracking pixel dropped.
        #expect(a.images == [URL(string: "https://quietdesk.example/images/desk.jpg")!])
        #expect(a.contentHTML.contains("<table class=\"g-data\">") && a.contentHTML.contains("<li>"))
        #expect(a.contentHTML.contains("<figcaption>"))
        for junk in ["cookies", "Great post", "Ten tips", "newsletter", "All rights reserved", "Archive", "track(", "font-family"] {
            #expect(!a.text.contains(junk), "should drop \(junk)")
            #expect(!a.contentHTML.contains(junk), "should drop \(junk)")
        }
        #expect(!a.contentHTML.contains("<script") && !a.contentHTML.contains("<style") && !a.contentHTML.contains("<button"))
        // The title is shown above the article, not repeated inside it.
        #expect(!a.contentHTML.contains("Why Slow Reading Still Matters"))
        #expect(!a.needsLogin)
    }

    @Test func chineseNewsPage() throws {
        let a = ArticleExtractor.extract(html: try page("chinese_news"), baseURL: URL(string: "http://news.example.cn/2026/12/01/a.html")!)
        #expect(a.title == "储能装机规模创新高 新型储能成为电力系统重要支撑")
        #expect(a.published == "2026-12-01")
        #expect(a.text.contains("累计装机规模超过一亿五千万千瓦"))
        #expect(a.text.contains("由“建得起”向“用得好”转变"))
        // Protocol-relative image gets the page's scheme; the ad banner is gone.
        #expect(a.images == [URL(string: "http://img.example.cn/2026/12/storage.jpg")!])
        for junk in ["首页", "热点推荐", "光伏组件价格", "版权所有", "分享到微博"] {
            #expect(!a.text.contains(junk), "should drop \(junk)")
        }
        #expect(!a.needsLogin)
    }

    @Test func weChatArticle() throws {
        let a = ArticleExtractor.extract(html: try page("wechat"), baseURL: URL(string: "https://mp.weixin.qq.com/s/AbCdEf")!)
        #expect(a.title == "一文读懂固态电池：从实验室到量产还有多远")
        #expect(a.byline == "李四")
        #expect(a.published == "2025-12-01 08:00")  // from `var ct` (the page fills it in with JavaScript)
        #expect(a.text.contains("固态电池被认为是下一代动力电池的重要方向"))
        #expect(a.text.contains("全固态电池的中试线"))
        #expect(a.headings == ["一、技术路线之争", "二、产业化进展"])
        // data-src (the real image), not the 1×1 placeholder in src.
        #expect(a.images == [URL(string: "https://mmbiz.qpic.cn/mmbiz_png/abc123/640?wx_fmt=png")!])
        for junk in ["阅读原文", "微信扫一扫", "写留言", "10万+"] {
            #expect(!a.text.contains(junk), "should drop \(junk)")
        }
        #expect(!a.needsLogin)
    }

    @Test func loginWallIsDetected() throws {
        let a = ArticleExtractor.extract(html: try page("login"), baseURL: URL(string: "https://market.example/premium")!)
        #expect(a.needsLogin)
        #expect(a.title == "Premium Analysis: Battery Prices in 2027")
    }

    @Test func tableLayoutPageDropsNavImagesAndUnwrapsLayoutTables() throws {
        // An old-school site (paulgraham.com style): nav image map and linked buttons in a narrow left column, a site
        // banner image linking home, the title as a picture, and the essay in nested layout tables.
        let a = ArticleExtractor.extract(html: try page("table_layout_essay"), baseURL: URL(string: "https://essays.example/finishing.html")!)
        #expect(a.title == "On Finishing Things")
        #expect(a.text.contains("Most projects do not fail at the start"))
        #expect(a.text.contains("less of it than people expect"))
        // Only the real figure survives (relative address resolved), with its caption.
        #expect(a.images == [URL(string: "https://essays.example/images/progress.png")!])
        #expect(a.contentHTML.contains("<figcaption>Effort over the life of a project.</figcaption>"))
        for junk in ["Home", "Essays", "FAQ", "btn-", "nav-map", "site-name", "trans_1x1", "storeCheckout"] {
            #expect(!a.contentHTML.contains(junk), "should drop \(junk)")
        }
        // Layout tables are unwrapped; the small data table stays, marked for the bordered style.
        #expect(a.contentHTML.components(separatedBy: "<table").count == 2)
        #expect(a.contentHTML.contains("<table class=\"g-data\"><tr><th>Stage</th>"))
        #expect(!a.contentHTML.contains("<td width") && !a.contentHTML.contains("border="))
        let doc = ArticleDocument.html(a, source: URL(string: "https://essays.example/finishing.html")!, imageFiles: ["img-0.png"])
        #expect(doc.contains("table.g-data th, table.g-data td { border"))
        #expect(doc.contains("th, td { border: 0;"))
    }

    @Test func layoutTableHeuristic() {
        func table(_ html: String) -> HTMLNode { HTMLParser.parse(html).descendants(["table"]).first! }
        #expect(ArticleExtractor.isLayoutTable(table("<table><tr><td>Only one row of cells</td><td>x</td></tr></table>")))
        #expect(ArticleExtractor.isLayoutTable(table("<table><tr><td>a</td></tr><tr><td>b</td></tr></table>")))
        #expect(ArticleExtractor.isLayoutTable(table("<table><tr><td><table><tr><td>a</td><td>b</td></tr></table></td></tr></table>")))
        #expect(!ArticleExtractor.isLayoutTable(table("<table><tr><th>K</th><th>V</th></tr><tr><td>a</td><td>1</td></tr></table>")))
        #expect(!ArticleExtractor.isLayoutTable(table("<table><tr><td>a</td><td>1</td></tr><tr><td>b</td><td>2</td></tr></table>")))
    }

    @Test func navAdsAndCommentsAroundShortArticle() {
        let html = """
        <html><head><title>Note</title></head><body>
        <div id="nav" class="menu"><ul><li><a href="/1">One</a></li><li><a href="/2">Two</a></li></ul></div>
        <div class="content"><p>This short note has just one real paragraph, long enough to count as prose, with commas, clauses, and a full stop.</p></div>
        <div id="disqus_thread" class="comments"><p>First comment, which is long enough to look like a paragraph to a naive extractor.</p></div>
        <div class="ad-slot sponsor"><p>Buy now, limited time offer, click here for great deals on everything you need.</p></div>
        </body></html>
        """
        let a = ArticleExtractor.extract(html: html, baseURL: URL(string: "https://x.example/n")!)
        #expect(a.text.contains("This short note has just one real paragraph"))
        #expect(!a.text.contains("First comment"))
        #expect(!a.text.contains("Buy now"))
        #expect(!a.text.contains("One"))
    }

    @Test func escapesTextAndKeepsOnlySafeLinks() {
        let html = """
        <body><article><p>Fish &amp; chips &lt;script&gt; are tasty, said the cook, and everybody nodded along happily.</p>
        <p><a href="javascript:alert(1)">bad link</a> and <a href="/ok" onclick="x()">good link</a>, with plenty of words after it to be prose.</p>
        <p onmouseover="steal()">Handlers vanish, attributes vanish, only the words of the paragraph remain in the clean copy.</p></article></body>
        """
        let a = ArticleExtractor.extract(html: html, baseURL: URL(string: "https://x.example/a/b")!)
        #expect(a.contentHTML.contains("Fish &amp; chips &lt;script&gt;"))
        #expect(!a.contentHTML.contains("javascript:"))
        #expect(a.contentHTML.contains("<a href=\"https://x.example/ok\">good link</a>"))
        #expect(!a.contentHTML.contains("onclick") && !a.contentHTML.contains("onmouseover"))
    }
}

@Suite struct HTMLParserTests {
    @Test func tolerantOfUnclosedTagsAndEntities() {
        let root = HTMLParser.parse("<div><p>One<p>Two &#x4E2D;&eacute;&nbsp;x<br>y<li>a<li>b</div><!-- c --><script>if (a < b) {}</script>")
        let ps = root.descendants(["p"])
        #expect(ps.count == 2)
        #expect(ps[0].innerText == "One")
        #expect(ps[1].textContent.hasPrefix("Two 中é\u{00A0}x"))
        #expect(root.descendants(["li"]).map(\.innerText) == ["a", "b"])
        #expect(root.descendants(["script"]).first?.textContent == "if (a < b) {}")
    }

    @Test func attributesQuotedUnquotedAndBare() {
        let root = HTMLParser.parse(#"<img src=a.png data-src='b.png' alt="x &amp; y" hidden>"#)
        let img = root.descendants(["img"]).first
        #expect(img?.attr("src") == "a.png")
        #expect(img?.attr("data-src") == "b.png")
        #expect(img?.attr("alt") == "x & y")
        #expect(img?.attr("hidden") == "")
    }
}

@Suite struct ArticleSupportTests {
    @Test func charsetDetection() {
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let text = "<html><head><meta charset=\"gb2312\"></head><body>中文新闻</body></html>"
        let data = text.data(using: gbk)!
        #expect(ArticleCharset.decode(data, contentType: nil).contains("中文新闻"))
        #expect(ArticleCharset.decode(data, contentType: "text/html; charset=GBK").contains("中文新闻"))
        // Undeclared and not UTF-8: GB18030 fallback.
        let bare = "<p>没有声明编码</p>".data(using: gbk)!
        #expect(ArticleCharset.decode(bare, contentType: "text/html").contains("没有声明编码"))
        #expect(ArticleCharset.decode(Data([0xEF, 0xBB, 0xBF] + Array("hé".utf8)), contentType: nil) == "hé")
    }

    @Test func documentReplacesImagesAndLeavesOutMissingOnes() {
        let article = Article(title: "T <1>", byline: "A", published: "2026-01-01", siteName: "S",
                              contentHTML: "<p>x</p><figure><img src=\"glossar-img:0\" alt=\"a\"></figure><p><img src=\"glossar-img:1\"></p>",
                              images: [URL(string: "https://e.x/a.png")!, URL(string: "https://e.x/b.png")!],
                              headings: [], text: "x", needsLogin: false)
        let html = ArticleDocument.html(article, source: URL(string: "https://e.x/post")!, imageFiles: ["img-0.png", nil])
        #expect(html.contains("<img src=\"img-0.png\" alt=\"a\">"))
        #expect(!html.contains("glossar-img"))
        #expect(!html.contains("<p></p>"))
        #expect(html.contains("<h1>T &lt;1&gt;</h1>"))
        #expect(html.contains("A · 2026-01-01 · S"))
        #expect(html.contains("https://e.x/post"))
        #expect(!html.contains("<script"))
    }

    @Test func addressNormalization() {
        #expect(WebPageFetcher.normalized("example.com/a")?.absoluteString == "https://example.com/a")
        #expect(WebPageFetcher.normalized("  http://x.example/p?q=1 \n")?.absoluteString == "http://x.example/p?q=1")
        #expect(WebPageFetcher.normalized("file:///etc/passwd") == nil)
        #expect(WebPageFetcher.normalized("javascript:alert(1)") == nil)
        #expect(WebPageFetcher.normalized("hello world") == nil)
        #expect(WebPageFetcher.normalized("") == nil)
    }

    @Test func imageSniffing() {
        #expect(WebPageFetcher.sniffImageType(Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: 0, count: 12))) == "image/jpeg")
        #expect(WebPageFetcher.sniffImageType(Data(Array("RIFF\0\0\0\0WEBPVP8 ".utf8))) == "image/webp")
        #expect(WebPageFetcher.sniffImageType(Data(Array("<html><body>nope</body></html>".utf8))) == nil)
    }
}

@Suite struct WebSpacingTests {
    @Test func brStacksAndEmptyBlocksCollapse() {
        let raw = "<div><br><br><p>One</p><br><br><br><br><p>Two</p><div> </div><br></div>"
        let tidy = ArticleExtractor.Writer.tidySpacing(raw)
        #expect(!tidy.contains("<br><br><br>"))
        #expect(!tidy.hasPrefix("<div><br>"))
        #expect(!tidy.contains("<div> </div>"))
        #expect(tidy.contains("<p>One</p>") && tidy.contains("<p>Two</p>"))
    }
}
