import AppKit
import PDFKit
import ReaderCore
import WebKit

// OWNER: Stage 5 Worker B.

/// Lays out one EPUB chapter (an XHTML file in the book's temp folder) into paginated PDF pages with real text,
/// using WebKit's print path. Offline: JavaScript off, every non-file request blocked, reads limited to the folder.
@MainActor
final class EPUBPageRenderer: NSObject, WKNavigationDelegate {
    struct PageSetup {
        var paper: NSSize
        var margin: CGFloat

        /// Letter where it's the local paper size, A4 everywhere else.
        static func forRegion(_ locale: Locale = .current) -> PageSetup {
            let letter: Set<String> = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "PR", "GT", "CR", "PA", "DO", "SV", "NI", "HN", "BZ"]
            let isLetter = locale.region.map { letter.contains($0.identifier) } ?? false
            return PageSetup(paper: isLetter ? NSSize(width: 612, height: 792) : NSSize(width: 595, height: 842), margin: 54)
        }

        var contentSize: NSSize { NSSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin) }
    }

    private let folder: URL
    private let setup: PageSetup
    private let webView: WKWebView
    private let window: NSWindow
    /// The one WebKit step in flight (a chapter load or its print), resumed by a delegate callback, the timeout or
    /// cancellation, whichever comes first.
    private var waiter: CheckedContinuation<Bool, any Error>?
    private var waiterID = 0
    private var timeoutTask: Task<Void, Never>?

    enum RenderError: Error { case timedOut }
    /// Longest wait for one chapter load or one chapter print.
    static let stepTimeout: Duration = .seconds(30)

    init(folder: URL, page setup: PageSetup) async throws {
        self.folder = folder.standardizedFileURL
        self.setup = setup

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.suppressesIncrementalRendering = true
        // Fail closed: without the rule list a book's <img src="https://…"> would load, so no rules, no layout.
        guard let rules = try? await Self.offlineRules() else { throw ConversionError.unreadable }
        config.userContentController.add(rules)

        let frame = NSRect(origin: .zero, size: setup.contentSize)
        webView = WKWebView(frame: frame, configuration: config)
        webView.appearance = NSAppearance(named: .aqua)  // black on white whatever the system appearance
        // WebKit's print path needs the view in a window; this one is never shown.
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        super.init()
        webView.navigationDelegate = self
    }

    /// PDF pages for one chapter file (inside the folder), as PDF data. Each step waits at most `stepTimeout`
    /// (then throws `RenderError.timedOut`) and stops at once when the task is cancelled.
    func render(_ file: URL, number: Int) async throws -> Data {
        _ = try await wait { webView.loadFileURL(file, allowingReadAccessTo: folder) }
        let out = folder.appendingPathComponent(".aireader-chapter-\(number).pdf")
        defer { try? FileManager.default.removeItem(at: out) }

        let info = NSPrintInfo()
        info.paperSize = setup.paper
        info.topMargin = setup.margin
        info.bottomMargin = setup.margin
        info.leftMargin = setup.margin
        info.rightMargin = setup.margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = false

        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds  // the print view starts at zero size otherwise
        let ok = try await wait {
            operation.runModal(for: window, delegate: self,
                               didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
        // Read into memory before the file is removed (a PDFDocument backed by the file would lose its pages).
        guard ok, let data = try? Data(contentsOf: out), !data.isEmpty else { throw ConversionError.unreadable }
        return data
    }

    /// Starts one WebKit step and waits for `finish`, at most `stepTimeout`, honouring cancellation.
    private func wait(_ start: () -> Void) async throws -> Bool {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Bool, any Error>) in
                waiterID &+= 1
                let id = waiterID
                waiter = c
                timeoutTask = Task { @MainActor [weak self] in
                    guard (try? await Task.sleep(for: Self.stepTimeout)) != nil else { return }
                    self?.finish(.failure(RenderError.timedOut), id: id)
                }
                start()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    /// Resumes the step in flight (if `id` is given, only when it is still that step).
    private func finish(_ result: Result<Bool, any Error>, id: Int? = nil) {
        guard let c = waiter, id == nil || id == waiterID else { return }
        waiter = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if case .failure = result { webView.stopLoading() }
        c.resume(with: result)
    }

    /// AppKit finishes a non-panel print operation on its own thread, so hop back to the main actor.
    @objc nonisolated private func printOperationDidRun(_ operation: NSPrintOperation, success: Bool,
                                                        contextInfo: UnsafeMutableRawPointer?) {
        Task { @MainActor in self.finish(.success(success)) }
    }

    // MARK: - Offline

    /// Blocks every request that isn't a local file: subresources (img, css, fonts, iframes, media) as well as
    /// navigations. The navigation delegate below also keeps navigations inside the book's folder.
    private static func offlineRules() async throws -> WKContentRuleList? {
        let json = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}},
         {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]
        """
        return try await WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: "AIReaderEPUBOffline2", encodedContentRuleList: json)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, url.isFileURL,
              url.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/")
        else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(true))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(ConversionError.unreadable))
    }
}

/// The reading stylesheet put into every chapter, the same book style as web pages (`ArticleDocument.css`): serif
/// 12 pt, line height 1.6 (1.75 for Chinese/Japanese), headings 21/15/13 pt, black on white, images inside the page.
nonisolated enum EPUBStyle {
    static let css = """
    :root { color-scheme: light only; }
    html, body { background: #fff !important; color: #000 !important; }
    body { font-family: ui-serif, "Songti SC", "Times New Roman", serif; font-size: 12pt; line-height: 1.6;
           margin: 0 !important; padding: 0 !important; -webkit-text-size-adjust: none; }
    :lang(zh) body, :lang(ja) body, body:lang(zh), body:lang(ja) { line-height: 1.75; }
    img, svg, video, object { max-width: 100% !important; max-height: 700pt !important; height: auto;
           object-fit: contain; break-inside: avoid; }
    h1 { font-size: 21pt; } h2 { font-size: 15pt; } h3 { font-size: 13pt; }
    h1, h2, h3, h4 { break-after: avoid; line-height: 1.3; }
    p { orphans: 2; widows: 2; }
    a { color: inherit; text-decoration: none; }
    """

    /// The chapter with the stylesheet as the last thing in `<head>` (so it wins over the book's own CSS at equal
    /// specificity), and without network-hint `<link>`s (preconnect, dns-prefetch, prefetch, preload, prerender),
    /// which content rule lists may not cover. Plain text edit, so no JavaScript is needed. Works in any charset the
    /// chapter declares (`EPUBPackage.editingText`): the bytes outside the edits are kept as they are.
    static func inject(into data: Data) -> Data {
        EPUBPackage.editingText(EPUBPackage.xmlSafeEntities(data)) { text in
            var html = EPUBPackage.removingNetworkHints(text)
            let cjk = isMostlyCJK(html) ? "body { line-height: 1.75; }" : ""  // books that don't set a language
            let style = "<style type=\"text/css\">\(css)\(cjk)</style>"
            if let head = html.range(of: "</head>", options: .caseInsensitive) {
                html.insert(contentsOf: style, at: head.lowerBound)
            } else if let body = html.range(of: "<body", options: .caseInsensitive) {
                html.insert(contentsOf: "<head>\(style)</head>", at: body.lowerBound)
            }  // neither: no place for the stylesheet, but the hint links are still gone
            return html
        }
    }

    /// Chinese/Japanese chapter text: at least a third of the letters in the first part of `<body>` are CJK.
    static func isMostlyCJK(_ html: String) -> Bool {
        let start = html.range(of: "<body", options: .caseInsensitive)?.upperBound ?? html.startIndex
        var cjk = 0, letters = 0, inTag = false
        for u in html[start...].unicodeScalars.prefix(20_000) {
            if u == "<" { inTag = true } else if u == ">" { inTag = false } else if !inTag, u.properties.isAlphabetic {
                letters += 1
                if (0x3040...0x30FF).contains(u.value) || (0x3400...0x9FFF).contains(u.value)
                    || (0xF900...0xFAFF).contains(u.value) { cjk += 1 }
            }
        }
        return letters > 0 && cjk * 3 >= letters
    }
}
