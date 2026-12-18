import AppKit
import PDFKit
import ReaderCore
import SwiftUI


/// Opening web pages (IDEAS §7): File → Open Web Page…, dragged links, `glossar://web?url=…` from the Share extension.
/// The page is downloaded once (only the address given, then its article images), cleaned like Safari Reader, laid
/// out into PDF pages in `~/Library/Caches/Glossar/Web/` and opened as a normal document window.
enum WebPageOpener {
    /// File → Open Web Page… (⇧⌘O) with no reader window to hold the address sheet: open the address on the clipboard,
    /// if there is one. (With a window, the menu shows `WebAddressSheet` on it instead.)
    @MainActor static func promptForURL() {
        guard let clip = NSPasteboard.general.string(forType: .string), clip.lowercased().hasPrefix("http"),
              let url = WebPageFetcher.normalized(clip) else { NSSound.beep(); return }
        open(url: url)
    }

    /// Like `open(url:)`, but returns the one-line error instead of showing an alert (nil when the page opened or the
    /// task was cancelled). Used by the address sheet.
    @MainActor static func openReporting(_ url: URL) async -> String? {
        guard let target = WebPageFetcher.normalized(url.absoluteString) else {
            return L10n.tr("That doesn\u{2019}t look like a web address.")
        }
        do {
            let (pdf, title) = try await load(target)
            let file = try await save(pdf, title: title)
            let failed: Bool = await withCheckedContinuation { continuation in
                NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, error in
                    continuation.resume(returning: error != nil)
                }
            }
            return failed ? L10n.tr("This page couldn\u{2019}t be laid out into pages.") : nil
        } catch is CancellationError {
            return nil
        } catch {
            return message(for: error)
        }
    }

    /// Fetch, clean, lay out into pages and open in a window. A problem shows in the address sheet of the front reader
    /// window (the same one-line error as File → Open Web Page…), never in a modal alert.
    @MainActor static func open(url: URL) {
        let target: URL
        if url.isFileURL {
            // Local files: saved web pages only (never any other file a link points at).
            guard canOpen(url) else { report(L10n.tr("That doesn\u{2019}t look like a web address."), for: url); return }
            target = url
        } else if let normalized = WebPageFetcher.normalized(url.absoluteString) {
            target = normalized
        } else {
            report(L10n.tr("That doesn\u{2019}t look like a web address."), for: url)
            return
        }
        let progress = WebProgressPanel(host: target.isFileURL ? target.lastPathComponent : (target.host() ?? target.absoluteString))
        let task = Task { @MainActor in
            defer { progress.close() }
            do {
                let (pdf, title) = try await load(target)
                let file = try await save(pdf, title: title)
                NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, error in
                    if error != nil { report(L10n.tr("This page couldn\u{2019}t be laid out into pages."), for: target) }
                }
            } catch is CancellationError {
                return
            } catch {
                report(message(for: error), for: target)
            }
        }
        progress.onCancel = { task.cancel() }
        progress.show()
    }

    /// True for addresses `open(url:)` takes: http(s) pages and local .html files (for link drops, Services, the
    /// Dock icon).
    nonisolated static func canOpen(_ url: URL) -> Bool {
        if url.isFileURL { return ["html", "htm", "xhtml"].contains(url.pathExtension.lowercased()) }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// The page address a web-page PDF was made from, for "Open in browser ↗" (nil for any other document).
    nonisolated static func sourceURL(of document: PDFDocument) -> URL? { WebPageConverter.sourceURL(of: document) }

    // MARK: - Pipeline

    /// PDF data and a title for the address. Web pages are cleaned and laid out; PDFs served directly pass through.
    @MainActor static func load(_ url: URL) async throws -> (Data, String) {
        let html: String
        let base: URL
        if url.isFileURL {
            (html, base) = try await readLocal(url)
        } else {
            switch try await WebPageFetcher().fetchPage(url) {
            case .pdf(let data, let finalURL):
                let name = finalURL.deletingPathExtension().lastPathComponent
                return (data, name.isEmpty ? (finalURL.host() ?? "Web Page") : name)
            case .html(let text, let finalURL):
                (html, base) = (text, finalURL)
            }
        }
        let article = await extract(html: html, base: base)
        if article.needsLogin { throw WebPageError.needsLogin }
        guard article.textWeight >= 40 || !article.images.isEmpty else { throw WebPageError.noArticle }
        let images = try await WebPageFetcher().fetchImages(article.images)
        let pdf = try await WebPageConverter.pdfData(article: article, images: images, source: url.isFileURL ? url : base)
        return (pdf, article.title)
    }

    @concurrent nonisolated private static func extract(html: String, base: URL) async -> Article {
        ArticleExtractor.extract(html: html, baseURL: base)
    }

    @concurrent nonisolated private static func readLocal(_ url: URL) async throws -> (String, URL) {
        guard let data = try? Data(contentsOf: url) else { throw WebPageError.notFound }
        guard data.count <= WebLimits.maxHTMLBytes else { throw WebPageError.tooLarge }
        return (ArticleCharset.decode(data, contentType: nil), url)
    }

    /// `~/Library/Application Support/Glossar/Web/<safe title>.pdf` (not Caches: macOS may empty it, which would break
    /// reopening and note links), written atomically, extension hidden so the window shows the page title. A name already open in a window gets a
    /// number, so an open document is never overwritten under it.
    @MainActor static func save(_ pdf: Data, title: String) async throws -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossar/Web", isDirectory: true)
        let base = safeFileName(title)
        var file = folder.appendingPathComponent(base + ".pdf")
        var n = 2
        while NSDocumentController.shared.document(for: file) != nil {
            file = folder.appendingPathComponent("\(base) \(n).pdf")
            n += 1
        }
        let destination = file
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try pdf.write(to: destination, options: .atomic)
            var values = URLResourceValues()
            values.hasHiddenExtension = true // the window title shows the page title, not "….pdf"
            var url = destination
            try? url.setResourceValues(values)
        }.value
        return destination
    }

    nonisolated static func safeFileName(_ title: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var s = String(String.UnicodeScalarView(title.unicodeScalars.map { banned.contains($0) ? " " : $0 }))
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 80 { s = String(s.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? "Web Page" : s
    }

    // MARK: - Errors

    @MainActor static func message(for error: any Error) -> String {
        switch error as? WebPageError {
        case .badAddress: return L10n.tr("That doesn\u{2019}t look like a web address.")
        case .offline: return L10n.tr("You\u{2019}re offline. Connect to the internet and try again.")
        case .cannotConnect: return L10n.tr("Couldn\u{2019}t reach this site. Check the address and try again.")
        case .timedOut: return L10n.tr("The site took too long to answer. Try again later.")
        case .notFound: return L10n.tr("This page wasn\u{2019}t found. It may have moved.")
        case .server(let code): return L10n.tr("The site had a problem (error %d). Try again later.", code)
        case .tooLarge: return L10n.tr("This page is too large to open.")
        case .notAPage: return L10n.tr("This address isn\u{2019}t a web page or a PDF.")
        case .needsLogin: return L10n.tr("This page needs a login; save it as PDF from your browser instead.")
        case .noArticle: return L10n.tr("No article text was found on this page. Web apps and feeds can\u{2019}t be opened; news, blogs and reports work best.")
        case nil:
            if let conversion = error as? ConversionError, conversion == .empty {
                return L10n.tr("No article text was found on this page. Web apps and feeds can\u{2019}t be opened; news, blogs and reports work best.")
            }
            return L10n.tr("This page couldn\u{2019}t be laid out into pages.")
        }
    }

    /// The problem as one line in the address sheet of the window in front (the address filled in, to edit or retry).
    /// With no reader window open there is no sheet to hold it, so the one alert remains.
    @MainActor private static func report(_ text: String, for url: URL) {
        if let model = TabRegistry.shared.model(for: NSApp.keyWindow ?? NSApp.mainWindow) {
            guard !model.showsWebPrompt else { return }
            model.webPromptStart = (url.isFileURL ? url.lastPathComponent : url.absoluteString, text)
            model.showsWebPrompt = true
        } else {
            showError(text)
        }
    }

    @MainActor private static func showError(_ text: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Can\u{2019}t open this page")
        alert.informativeText = text
        alert.addButton(withTitle: L10n.tr("OK"))
        alert.runModal()
    }
}

/// "Opening example.com…" with a spinner and Cancel, shown while a page downloads and is laid out.
@MainActor
private final class WebProgressPanel: NSObject {
    var onCancel: (() -> Void)?
    private let panel: NSPanel
    private var closed = false

    init(host: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 64),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: L10n.tr("Opening %@\u{2026}", host))
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cancel = NSButton(title: L10n.tr("Cancel"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        cancel.controlSize = .small
        let row = NSStackView(views: [spinner, label, cancel])
        row.orientation = .horizontal
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        row.setHuggingPriority(.defaultHigh, for: .vertical)
        panel.contentView = row
    }

    func show() {
        guard !closed else { return }
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        closed = true
        panel.orderOut(nil)
    }

    @objc private func cancelTapped() {
        onCancel?()
        close()
    }
}

/// macOS Service "Open in Glossar" (Info.plist NSServices): right-click a link or selected address in Safari,
/// Chrome or any app → Services. Needs `NSApp.servicesProvider = WebServiceProvider.shared` at launch.
final class WebServiceProvider: NSObject {
    static let shared = WebServiceProvider()

    @objc func openInGlossar(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let url = Self.webURL(from: pasteboard) {
            WebPageOpener.open(url: url)
        } else {
            error.pointee = L10n.tr("That doesn\u{2019}t look like a web address.") as NSString
        }
    }

    /// A web address from a pasteboard: a URL item, or the first http(s) address in text.
    static func webURL(from pasteboard: NSPasteboard) -> URL? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
           let url = urls.first(where: { WebPageOpener.canOpen($0) }) { return url }
        guard let text = pasteboard.string(forType: .string) else { return nil }
        return firstWebURL(in: text)
    }

    nonisolated static func firstWebURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            if let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        }
        return WebPageFetcher.normalized(text)
    }
}


/// File → Open Web Page…: the address field as a sheet on the reader window. Problems show as one quiet line here
/// (U16), never as an alert.
struct WebAddressSheet: View {
    @Binding var isPresented: Bool
    /// An address that failed to open elsewhere (a dropped link, a Service) and why: shown filled in.
    var start: (address: String, problem: String)?
    @State private var text = ""
    @State private var problem: String?
    @State private var loading = false
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Open Web Page")).font(.headline)
            Text(L10n.tr("Paste the address of an article, blog post or news page."))
                .font(.callout).foregroundStyle(.secondary)
            TextField(L10n.tr("Web address"), text: $text, prompt: Text("https://"))
                .textFieldStyle(.roundedBorder)
                .lineLimit(1)
                .focused($focused)
                .disabled(loading)
                .onSubmit { go() }
                .onChange(of: text) { _, _ in problem = nil }
                .accessibilityLabel(L10n.tr("Web address"))
            Text(problem ?? " ")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .opacity(problem == nil ? 0 : 1)
                .accessibilityHidden(problem == nil)
            HStack(spacing: 10) {
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("Cancel"), role: .cancel) { task?.cancel(); isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Open")) { go() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            if let start {
                text = start.address
                problem = start.problem
            } else if let clip = NSPasteboard.general.string(forType: .string), clip.lowercased().hasPrefix("http"),
               let url = WebPageFetcher.normalized(clip) {
                text = url.absoluteString
            }
            focused = true
        }
        .onDisappear { task?.cancel() }
    }

    private func go() {
        guard !loading else { return }
        guard let url = WebPageFetcher.normalized(text) else {
            problem = L10n.tr("That doesn\u{2019}t look like a web address.")
            return
        }
        loading = true
        problem = nil
        task = Task { @MainActor in
            let error = await WebPageOpener.openReporting(url)
            loading = false
            if let error { problem = error } else if !Task.isCancelled { isPresented = false }
        }
    }
}
