import AppKit
import Observation
import PDFKit
import ReaderCore

enum LoadState: Equatable {
    case loading, ready, locked, corrupt
    /// Word / EPUB being laid out into pages.
    case converting
    /// Word / EPUB that couldn't be converted (the line to show).
    case unconvertible(String)
}

/// Per-tab state: the PDF, view hooks, search and the chat. Tabs of one window group share a `TopicSession`.
@Observable
final class ReaderModel: TopicMember {
    var pdf: PDFDocument?
    var loadState: LoadState = .loading
    var pageIndex = 0
    var pageCount = 0
    var hasTextLayer = true
    /// A scanned file whose words are being recognised (Vision, on this Mac): the sidebar shows a quiet line.
    private(set) var isReadingScan = false
    var unlockFailed = false

    /// D18: closed in every new window (not persisted); demo launches keep it open so screenshots show it.
    var sidebarOpen: Bool = LaunchOptions.isDemo && !LaunchOptions.demoHelper // S7: the tour teaches opening it

    var searchText = ""
    var showGoTo = false
    /// File › Open Web Page…: the address sheet on this window.
    var showsWebPrompt = false
    /// An address another route (drop, Service, Share) could not open, with the reason: the sheet opens with it.
    @ObservationIgnored var webPromptStart: (address: String, problem: String)?
    /// Bumped when the sidebar opens with a waiting quote: the composer takes focus (U5).
    var focusComposerToken = 0
    var goToText = ""
    private(set) var hitCount = 0
    private var hits: [PDFSelection] = []
    private var hitIndex = 0

    let session = ChatSession()
    /// Box and ask.
    let box = BoxSelectionModel()
    /// Bilingual reading mode.
    let bilingual = BilingualModel()

    /// Original PDF or bilingual text view. Set it from anywhere (toolbar, menu, restore); `bilingual` is told.
    /// the sidebar shows this document's notes instead of the chat.
    var showsNotes = false
    /// the opened file (notes link back to it); nil for documents without a file.
    @ObservationIgnored var fileURL: URL?
    /// left sidebar with page thumbnails; remembered across launches.
    var thumbnailsOpen: Bool = UserDefaults.standard.bool(forKey: "thumbnails.open") {
        didSet { UserDefaults.standard.set(thumbnailsOpen, forKey: "thumbnails.open") }
    }
    var viewMode: ReaderViewMode = .original {
        didSet { if viewMode != oldValue { bilingual.viewModeDidChange(viewMode) } }
    }

    init() {
        // The quote stays in the chat; the selection in the document goes away once the request is sent.
        session.onSend = { [weak self] in self?.pdfView?.clearSelection() }
        session.onRevealArea = { [weak self] page, rect in self?.revealArea(pageIndex: page, rect: rect) }
        box.reader = self
        bilingual.reader = self
    }
    @ObservationIgnored weak var pdfView: PDFView?
    /// Page thumbnails, rendered off the main thread from the renderer's own copy of the file.
    @ObservationIgnored private(set) var thumbnails: ThumbnailRenderer?
    /// Pages (0-based) with an AI highlight or quote link: the thumbnail sidebar marks them with a dot.
    private(set) var aiMarkedPages: Set<Int> = []
    private var index: DocumentTextIndex?
    @ObservationIgnored private var prep: DocumentPrep?
    @ObservationIgnored private var prepTask: Task<Void, Never>?
    @ObservationIgnored private var warmupTask: Task<Void, Never>?
    @ObservationIgnored private var prepKey: Task<String, Never>?
    private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// The password the user typed for a locked file (the scan reader works on its own copy).
    @ObservationIgnored private var unlockPassword: String?

    // MARK: Topic session (tabs)

    /// Shared with the other tabs of this window group; its memory dies with the last tab.
    private(set) var topic = TopicSession()
    private(set) var handle: DocumentHandle?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var fileName: String?
    @ObservationIgnored private var closeObserver: (any NSObjectProtocol)?

    var documentName: String {
        fileName ?? window?.representedURL?.lastPathComponent ?? window?.title ?? L10n.tr("Document")
    }
    var textSource: (any QuoteTextSource)? { index }
    /// Text extraction actor (off the main thread). Nil until the file is loaded.
    var textIndex: DocumentTextIndex? { index }
    /// Background prep (pages, page index, overview with key terms). Nil until the file is loaded.
    var documentPrep: DocumentPrep? { prep }
    /// Stable per-file key (content hash, same as the prep cache) for remembering per-document state.
    func documentKey() async -> String? { await prepKey?.value }

    /// Called once the tab has a window: join the topic and watch the tab group.
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        if handle == nil { join(topic) }
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowClosed() }
            }
        }
        TabRegistry.shared.register(self)
    }

    private func join(_ new: TopicSession) {
        topic = new
        handle = new.join(self)
        session.topic = new
        session.handle = handle
    }

    /// This tab joined another tab group (or was dropped into one): use that group's topic.
    func adopt(_ new: TopicSession) {
        guard new !== topic else { return }
        if let handle { topic.leave(handle) }
        session.clearHighlightsAndLinks() // handles belong to the old topic
        join(new)
    }

    func refreshName() {
        if let handle { topic.rename(handle, to: documentName) }
    }

    private func windowClosed() {
        session.shutdown()
        box.cancel()
        bilingual.shutdown()
        prepTask?.cancel()
        warmupTask?.cancel()
        scanTask?.cancel()
        savedHighlightTask?.cancel()
        clearAIHighlights()
        if let handle { topic.leave(handle) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
    }

    // MARK: Reveal, flash, AI highlights

    private var flashTask: Task<Void, Never>?
    private var flashSelection: PDFSelection?
    private var aiAnnotations: [(page: PDFPage, annotation: PDFAnnotation)] = []
    /// Tooltips of the AI highlights, kept here (never in `annotation.contents`, which PDFKit draws as a comment icon).
    private var aiTips: [ObjectIdentifier: String] = [:]

    func aiTip(for annotation: PDFAnnotation) -> String? { aiTips[ObjectIdentifier(annotation)] }
    private var aiItems: [AIHighlight] = []
    /// Which AI highlight each annotation draws (for Keep).
    @ObservationIgnored private var aiSources: [ObjectIdentifier: AIHighlight] = [:]
    /// Saved-note highlights: soft yellow, kept while the notes exist, never written to the file.
    @ObservationIgnored private var savedAnnotations: [(page: PDFPage, annotation: PDFAnnotation)] = []
    @ObservationIgnored private var savedHighlightTask: Task<Void, Never>?
    @ObservationIgnored private var observingNotes = false

    private func bringToFront() -> Bool {
        guard let window else { return false }
        let switched = window.tabGroup?.selectedWindow !== window
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
        return switched
    }

    func reveal(_ match: QuoteMatch) {
        let switched = bringToFront()
        let fromBilingual = viewMode != .original
        if viewMode != .original { viewMode = .original }
        Task {
            // A tab that was hidden needs a moment to lay out before it can scroll; coming from bilingual mode,
            // wait for the cross-fade so the flash is seen.
            if fromBilingual { try? await Task.sleep(for: .milliseconds(300)) }
            else if switched { try? await Task.sleep(for: .milliseconds(150)) }
            guard let page = pdf?.page(at: match.pageIndex),
                  let sel = page.selection(for: NSRange(location: match.location, length: match.length)) else { return }
            pdfView?.go(to: sel)
            flash(sel)
        }
    }

    /// Jump back to a box (the chat thumbnail of a Box and ask question): original view, scroll there, outline it.
    func revealArea(pageIndex: Int, rect: CGRect) {
        let switched = bringToFront()
        if viewMode != .original { viewMode = .original }
        Task {
            if switched { try? await Task.sleep(for: .milliseconds(150)) }
            guard let page = pdf?.page(at: pageIndex) else { return }
            pdfView?.go(to: rect, on: page)
            box.flash(pageIndex: pageIndex, rect: rect)
        }
    }

    // MARK: Entry points (toolbar, menus, context menu)

    /// Toolbar "box" button and AI menu: switch to the PDF if needed, then arm box drawing.
    func beginBoxSelection() {
        guard loadState == .ready else { return }
        if viewMode != .original { viewMode = .original }
        box.begin()
    }

    /// Right-click a page → "Read This Page Bilingual".
    func readPageBilingual(_ pageIndex: Int) {
        guard loadState == .ready else { return }
        bilingual.start(atPage: pageIndex)
        viewMode = .bilingual
    }

    func revealPage(_ pageIndex: Int) {
        let switched = bringToFront()
        if viewMode != .original { viewMode = .original }
        Task {
            if switched { try? await Task.sleep(for: .milliseconds(150)) }
            if let page = pdf?.page(at: pageIndex) { pdfView?.go(to: page) }
        }
    }

    /// About one second: a soft accent wash that fades out (Reduce Motion: no fade, just held, then gone).
    private func flash(_ sel: PDFSelection) {
        flashTask?.cancel()
        let reduce = Motion.reduce
        flashSelection = sel
        flashTask = Task { [weak self] in
            @MainActor func set(_ alpha: CGFloat) {
                sel.color = NSColor.controlAccentColor.withAlphaComponent(alpha)
                self?.refreshHighlightedSelections()
            }
            set(0.35)
            if reduce {
                try? await Task.sleep(for: .seconds(1))
            } else {
                try? await Task.sleep(for: .milliseconds(350))
                for step in 1...10 {
                    guard !Task.isCancelled else { return }
                    set(0.35 * (1 - CGFloat(step) / 10))
                    try? await Task.sleep(for: .milliseconds(65))
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.flashSelection = nil
            self.refreshHighlightedSelections()
        }
    }

    private func refreshHighlightedSelections() {
        let all = hits + (flashSelection.map { [$0] } ?? [])
        pdfView?.highlightedSelections = all.isEmpty ? nil : all
    }

    func showAIHighlights(_ items: [AIHighlight]) {
        clearAIHighlights()
        aiItems = items
        aiMarkedPages = Set(items.map(\.match.pageIndex))
        reapplyAIHighlights()
    }

    func pdfViewAttached() { reapplyAIHighlights() }

    private func reapplyAIHighlights() {
        for entry in aiAnnotations { entry.page.removeAnnotation(entry.annotation) }
        aiAnnotations = []
        aiTips = [:]
        aiSources = [:]
        guard let pdf else { return }
        for item in aiItems {
            guard let page = pdf.page(at: item.match.pageIndex),
                  let sel = page.selection(for: NSRange(location: item.match.location, length: item.match.length)) else { continue }
            guard let (box, points) = Self.markupShape(sel, on: page) else { continue }
            // A light accent wash plus a thin underline (saved highlights: soft yellow, no underline).
            for (type, alpha) in [(PDFAnnotationSubtype.highlight, 0.12), (.underline, 0.7)] {
                let annotation = PDFAnnotation(bounds: box, forType: type, withProperties: nil)
                annotation.markupType = type == .highlight ? .highlight : .underline
                annotation.color = NSColor.controlAccentColor.withAlphaComponent(alpha)
                annotation.userName = ProbePDFView.aiHighlightMarker
                annotation.quadrilateralPoints = points
                page.addAnnotation(annotation)
                aiAnnotations.append((page, annotation))
                aiTips[ObjectIdentifier(annotation)] = item.tip
                aiSources[ObjectIdentifier(annotation)] = item
            }
        }
        pdfView?.needsDisplay = true
    }

    func clearAIHighlights() {
        aiItems = []
        if !aiMarkedPages.isEmpty { aiMarkedPages = [] }
        for entry in aiAnnotations { entry.page.removeAnnotation(entry.annotation) }
        aiAnnotations = []
        aiTips = [:]
        aiSources = [:]
        pdfView?.needsDisplay = true
    }

    /// Bounds and quad points of a selection, line by line (one markup annotation covers every line).
    private static func markupShape(_ sel: PDFSelection, on page: PDFPage) -> (CGRect, [NSValue])? {
        let rects = sel.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
        guard let first = rects.first else { return nil }
        let box = rects.dropFirst().reduce(first) { $0.union($1) }
        let points = rects.flatMap { r -> [NSValue] in
            let l = r.minX - box.minX, rt = r.maxX - box.minX, b = r.minY - box.minY, t = r.maxY - box.minY
            return [NSPoint(x: l, y: t), NSPoint(x: rt, y: t), NSPoint(x: l, y: b), NSPoint(x: rt, y: b)].map { NSValue(point: $0) }
        }
        return (box, points)
    }

    // MARK: Saved highlights and Keep

    /// True when the annotation is an AI highlight that Keep can turn into a saved note.
    func canKeep(_ annotation: PDFAnnotation) -> Bool { aiSources[ObjectIdentifier(annotation)] != nil }

    /// "Keep" on an AI highlight: its passage becomes a saved note (and a saved highlight).
    func keepAIHighlight(_ annotation: PDFAnnotation) {
        guard let item = aiSources[ObjectIdentifier(annotation)], let pdf,
              let page = pdf.page(at: item.match.pageIndex),
              let text = page.selection(for: NSRange(location: item.match.location, length: item.match.length))?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        // The full answer when it is this tab's own latest answer; otherwise the start shown in the tooltip.
        let messages = session.messages
        var answer = item.tip
        var question: String?
        if let i = messages.lastIndex(where: { $0.role == .assistant }),
           messages[i].parsed?.verifiedMatches.contains(item.match) == true, let full = messages[i].contextText {
            answer = full
            if let user = messages[..<i].last(where: { $0.role == .user }) {
                question = user.kind == .ask ? user.text : L10n.tr(user.text)
            }
        }
        NoteStore.shared.save(SavedNote(documentName: documentName, documentPath: fileURL?.path,
                                        pageIndex: item.match.pageIndex, quote: text, question: question, answer: answer))
    }

    /// Draws the saved notes' quotes; follows the note store from now on.
    func refreshSavedHighlights() {
        observeNotes()
        savedHighlightTask?.cancel()
        guard let index, loadState == .ready else { return }
        let store = NoteStore.shared
        savedHighlightTask = Task { [weak self] in
            await store.loaded()
            guard let self, !Task.isCancelled else { return }
            let notes = store.notes(forDocumentAt: self.fileURL?.path, named: self.documentName)
            var wanted: [(page: Int, quote: String, text: String)] = []
            for note in notes {
                guard let page = note.pageIndex, let quote = note.quote, !quote.isEmpty,
                      let text = await index.pageText(page) else { continue }
                wanted.append((page, quote, text))
            }
            let found = await Task.detached(priority: .utility) {
                wanted.compactMap { w in NoteRules.range(of: w.quote, inPage: w.text).map { (w.page, $0) } }
            }.value
            guard !Task.isCancelled else { return }
            self.drawSavedHighlights(found)
        }
    }

    private func observeNotes() {
        guard !observingNotes else { return }
        observingNotes = true
        withObservationTracking { _ = NoteStore.shared.revision } onChange: { [weak self] in
            Task { @MainActor in
                self?.observingNotes = false
                self?.refreshSavedHighlights()
            }
        }
    }

    private func drawSavedHighlights(_ ranges: [(Int, NSRange)]) {
        for entry in savedAnnotations { entry.page.removeAnnotation(entry.annotation) }
        savedAnnotations = []
        guard let pdf else { return }
        for (pageIndex, range) in ranges {
            guard let page = pdf.page(at: pageIndex), let sel = page.selection(for: range),
                  let (box, points) = Self.markupShape(sel, on: page) else { continue }
            let annotation = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
            annotation.markupType = .highlight
            annotation.color = NSColor.systemYellow.withAlphaComponent(0.35)
            annotation.userName = ProbePDFView.savedHighlightMarker
            annotation.quadrilateralPoints = points
            page.addAnnotation(annotation)
            savedAnnotations.append((page, annotation))
        }
        pdfView?.needsDisplay = true
    }

    // MARK: Loading

    func load(data: Data) {
        guard pdf == nil else { return }
        guard let document = PDFDocument(data: data) else {
            loadState = .corrupt
            return
        }
        pdf = document
        pageCount = document.pageCount
        let index = DocumentTextIndex(data: data)
        self.index = index
        thumbnails = ThumbnailRenderer(data: data)
        prepKey = Task.detached(priority: .utility) { PrepCache.key(for: data) }
        session.index = index
        session.topic = topic
        session.handle = handle
        if document.isLocked {
            loadState = .locked
            return
        }
        finishLoading()
    }

    private func finishLoading() {
        loadState = .ready
        // Saved chat for this file, as soon as it loads (not only once the sidebar shows).
        Task { [weak self] in
            guard let self, let key = await self.documentKey() else { return }
            await self.session.restoreSavedChat(documentKey: key)
        }
        guard let index else { return }
        startPrep(index)
        bilingual.documentDidLoad()
        refreshSavedHighlights()
        Task {
            let has = await index.hasTextLayer()
            hasTextLayer = has
            if !has { startReadingScan(index) }
            if let q = LaunchOptions.demoQuote, !q.isEmpty {
                let page = await index.pageContaining(q) ?? 0
                session.setQuote(QuoteRef(selection: q, pageIndex: page))
            }
        }
    }

    /// Background prep on open (IDEAS.md §5): text + page index, then one overview request, plus a warm-up of a
    /// local model. Everything runs off the main thread; questions never wait for it and errors stay silent.
    private func startPrep(_ index: DocumentTextIndex, afterScan: Bool = false) {
        prepTask?.cancel()
        let prep = DocumentPrep()
        self.prep = prep
        session.prep = prep
        let settings = SettingsStore.shared
        let configured = settings.isConfigured
        let local = settings.provider.isLocal
        let thinks = ModelTraits.thinks(settings.modelLabel)
        let language = settings.appLanguage
        session.isPreparing = true
        let keyTask = prepKey

        if !afterScan, configured, local, ModelWarmup.shouldWarm(settings.provider), !LaunchOptions.isDemo {
            warmupTask = Task {
                guard let setup = try? await settings.makeProvider() else { return }
                await ModelWarmup.run(setup.provider)
            }
        }
        prepTask = Task { [weak self] in
            var config: OverviewConfig?
            if configured, let setup = try? await settings.makeProvider(), !(setup.provider is DemoProvider) {
                config = OverviewConfig(provider: setup.provider, language: language, budget: setup.budget,
                                        isLocal: local, thinks: thinks)
            }
            // The text read from a scan is a different document from the empty one cached at open.
            let baseKey = await keyTask?.value
            let key = afterScan ? baseKey.map { $0 + "+scan" } : baseKey
            let title = await index.title
            if local, let config {
                // A local model answers one request at a time: text first, then the overview only while no
                // question is running. A question that starts mid-overview cancels it; it runs again afterwards.
                await prep.prepare(source: index, cacheKey: key, title: title, overview: nil)
                // "Preparing document…" only while the overview actually runs, not while it waits for the model.
                await Self.overviewWhenIdle(prep: prep, index: index, key: key, title: title, config: config) { running in
                    self?.session.isPreparing = running
                }
            } else {
                await prep.prepare(source: index, cacheKey: key, title: title, overview: config)
            }
            guard !Task.isCancelled else { return }
            self?.session.isPreparing = false
        }
    }

    private static func overviewWhenIdle(prep: DocumentPrep, index: DocumentTextIndex, key: String?, title: String?,
                                         config: OverviewConfig, running: @escaping (Bool) -> Void) async {
        let requests = UserRequests.shared
        while !Task.isCancelled {
            if !requests.isIdle { running(false) }
            let waiting = requests.observeBusy { running(false) }
            await requests.waitUntilIdle()
            requests.removeObserver(waiting)
            guard !Task.isCancelled else { return }
            running(true)
            let run = Task { await prep.prepare(source: index, cacheKey: key, title: title, overview: config) }
            var interrupted = false
            let observer = requests.observeBusy { interrupted = true; run.cancel() }
            await withTaskCancellationHandler { await run.value } onCancel: { run.cancel() }
            requests.removeObserver(observer)
            if !interrupted { return }
        }
    }

    func unlock(_ password: String) {
        guard let pdf, pdf.unlock(withPassword: password) else {
            unlockFailed = true
            return
        }
        unlockFailed = false
        unlockPassword = password
        pageCount = pdf.pageCount
        box.documentUnlocked(password: password)
        if let thumbnails { Task { await thumbnails.unlock(password) } }
        Task {
            _ = await index?.unlock(password)
            finishLoading()
        }
    }

    // MARK: Scanned pages (Vision, on this Mac, off the main thread)

    /// A file with no text layer: its pages are read one by one, the one on screen first. Each finished page replaces the
    /// scanned one (picture + invisible words), so selecting, quoting and searching work as on any text PDF. Box and Ask
    /// keeps working throughout; nothing leaves the Mac.
    private func startReadingScan(_ index: DocumentTextIndex) {
        scanTask?.cancel()
        guard let data = bilingual.fileData else { return }
        let password = unlockPassword
        let start = pageIndex
        isReadingScan = true
        HelperModel.shared.notify(.scannedDocumentOpened)
        let cacheKey = LaunchOptions.isDemo ? nil : prepKey
        scanTask = Task { [weak self] in
            let pages = ScanText.order(ScanText.pagesToRead(hasText: await index.pagesWithText()), startingAt: start)
            // Pages recognised on an earlier visit come from Application Support: no second Vision pass.
            let key = await cacheKey?.value
            let known = key.map { key in ScanCache.load(key: key) } ?? [:]
            let (stream, continuation) = AsyncStream.makeStream(of: ScannedPage.self)
            let worker = Task.detached(priority: .utility) {
                ScannedPageReader.read(data: data, password: password, pages: pages, known: known) { continuation.yield($0) }
                continuation.finish()
            }
            var foundText = false
            var fresh: [Int: [RecognizedLine]] = [:]
            await withTaskCancellationHandler {
                for await page in stream {
                    guard let self else { break }
                    if known[page.index] == nil { fresh[page.index] = page.lines }
                    if await self.showRecognized(page, in: index) { foundText = true }
                }
            } onCancel: { worker.cancel() }
            if let key, !fresh.isEmpty {
                let toSave = fresh
                await Task.detached(priority: .utility) { ScanCache.save(toSave, key: key) }.value // kept even when cancelled
            }
            guard let self, !Task.isCancelled else { return }
            self.isReadingScan = false
            guard foundText else { return } // blank or picture-only: the sidebar keeps saying there is no text
            self.hasTextLayer = true
            if let index = self.index { self.startPrep(index, afterScan: true) } // the AI's whole-document context
            self.refreshSavedHighlights()
        }
    }

    /// Swaps the scanned page for its text-layer twin without moving the view, and tells the index what it says.
    private func showRecognized(_ scanned: ScannedPage, in index: DocumentTextIndex) async -> Bool {
        bilingual.recognized(scanned.lines, page: scanned.index)
        guard let pdf, let data = scanned.pdfData, scanned.index < pdf.pageCount,
              let page = PDFDocument(data: data)?.page(at: 0) else { return false }
        let scroll = pdfView?.documentView?.enclosingScrollView
        let offset = scroll?.contentView.bounds.origin
        pdf.insert(page, at: scanned.index + 1)
        pdf.removePage(at: scanned.index)
        // A new page object makes PDFKit lay the document out again; put the view back where it was.
        if let scroll, let offset {
            func restore() { scroll.contentView.scroll(to: offset); scroll.reflectScrolledClipView(scroll.contentView) }
            restore()
            DispatchQueue.main.async { restore() }
        }
        pdfView?.needsDisplay = true
        await index.setRecognizedText(page.string ?? scanned.text, forPage: scanned.index)
        return true
    }

    // MARK: Selection and pages

    func selectionChanged(text: String, pageIndex: Int) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return } // clicking elsewhere keeps the quote
        session.setQuote(QuoteRef(selection: text, pageIndex: pageIndex))
    }

    func pageChanged(_ i: Int) {
        pageIndex = i
        session.currentPage = i
    }

    // MARK: Zoom and navigation

    /// In Bilingual the zoom commands change the text size; in Original they zoom the PDF.
    func zoomIn() {
        if viewMode == .bilingual { bilingual.zoomIn(); return }
        pdfView?.autoScales = false; pdfView?.zoomIn(nil)
    }
    func zoomOut() {
        if viewMode == .bilingual { bilingual.zoomOut(); return }
        pdfView?.autoScales = false; pdfView?.zoomOut(nil)
    }
    func actualSize() {
        if viewMode == .bilingual { bilingual.resetTextScale(); return }
        pdfView?.autoScales = false; pdfView?.scaleFactor = 1.0
    }

    func goToPage() {
        guard let pdf, let n = Int(goToText.trimmingCharacters(in: .whitespaces)), n >= 1 else { return }
        if viewMode == .bilingual {
            bilingual.scrolledPage = min(n, pdf.pageCount) - 1
            return
        }
        if let page = pdf.page(at: min(n, pdf.pageCount) - 1) { pdfView?.go(to: page) }
    }

    /// Thumbnail sidebar click: that page in the PDF, or that page's paragraphs in bilingual mode.
    func showPage(_ i: Int) {
        guard let pdf, i >= 0, i < pdf.pageCount else { return }
        if viewMode == .bilingual {
            bilingual.scrolledPage = i
            return
        }
        guard let page = pdf.page(at: i) else { return }
        pdfView?.go(to: page)
        pageChanged(i) // highlight right away; PDFViewPageChanged confirms
    }

    // MARK: Search (off the main thread, on the index copy)

    func runSearch() {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let index, let pdf else { clearSearch(); return }
        searchTask = Task {
            let found = await index.search(query)
            guard !Task.isCancelled else { return }
            var selections: [PDFSelection] = []
            for h in found {
                guard let page = pdf.page(at: h.pageIndex),
                      let sel = page.selection(for: NSRange(location: h.location, length: h.length)) else { continue }
                sel.color = .findHighlightColor
                selections.append(sel)
            }
            hits = selections
            hitCount = selections.count
            hitIndex = 0
            refreshHighlightedSelections()
            focusHit()
        }
    }

    func clearSearch() {
        searchTask?.cancel()
        hits = []
        hitCount = 0
        refreshHighlightedSelections()
    }

    func findNext() { step(1) }
    func findPrevious() { step(-1) }

    private func step(_ delta: Int) {
        guard !hits.isEmpty else { runSearch(); return }
        hitIndex = (hitIndex + delta + hits.count) % hits.count
        focusHit()
    }

    private func focusHit() {
        guard hitIndex < hits.count else { return }
        let sel = hits[hitIndex]
        if viewMode != .original { viewMode = .original }
        pdfView?.go(to: sel)
    }
}
