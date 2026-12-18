import AppKit
import Observation
import PDFKit
import ReaderCore
import SwiftUI

/// How the document area shows the document.
enum ReaderViewMode: String, Equatable, CaseIterable {
    case original, bilingual
}

enum BilingualLayout: String, Equatable, CaseIterable {
    /// Paragraph, then its translation below (default, owner decision).
    case interleaved
    /// Original left, translation right.
    case sideBySide
}

/// Bilingual reading state of one tab: paragraphs, translations, layout, the suggestion bar.
@Observable
final class BilingualModel {
    @ObservationIgnored weak var reader: ReaderModel?
    var layout: BilingualLayout = BilingualLayout(rawValue: UserDefaults.standard.string(forKey: "bilingualLayout") ?? "") ?? .interleaved {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "bilingualLayout") }
    }

    /// Text size factor of the bilingual view (0.8-1.6), remembered. ⌘+ / ⌘− / ⌘0 and the toolbar zoom drive it.
    private(set) var textScale: Double = {
        let saved = UserDefaults.standard.object(forKey: "bilingualTextScale") as? Double
        return TextScale.clamp(saved ?? TextScale.normal)
    }()

    func zoomIn() { setTextScale(TextScale.stepped(textScale, by: 1)) }
    func zoomOut() { setTextScale(TextScale.stepped(textScale, by: -1)) }
    func resetTextScale() { setTextScale(TextScale.normal) }

    private func setTextScale(_ value: Double) {
        let clamped = TextScale.clamp(value)
        guard clamped != textScale else { return }
        textScale = clamped
        UserDefaults.standard.set(clamped, forKey: "bilingualTextScale")
    }

    /// Below this width Side by Side reads badly, so the view falls back to Interleaved.
    static let sideBySideMinWidth: CGFloat = 640
    private(set) var isNarrow = false
    func viewWidthChanged(_ width: CGFloat) {
        let narrow = width > 0 && width < Self.sideBySideMinWidth
        if narrow != isNarrow { isNarrow = narrow }
    }
    var effectiveLayout: BilingualLayout { layout == .sideBySide && isNarrow ? .interleaved : layout }

    /// Menu: pick a layout; from Original this also opens the bilingual view.
    func chooseLayout(_ new: BilingualLayout) {
        layout = new
        if reader?.viewMode == .original { reader?.viewMode = .bilingual }
    }

    /// No model chosen yet: one bar on top instead of an error under every paragraph.
    var needsModel: Bool { !SettingsStore.shared.isConfigured }
    /// A model was chosen while the view was open: start translating.
    func modelChosen() { schedule() }

    /// The file's bytes, set by ReaderWindow before loading (the paragraph reader opens its own copy).
    @ObservationIgnored var fileData: Data?

    // Shown by the views.
    private(set) var paragraphs: [Int: [PageParagraph]] = [:]
    private(set) var translations: [Int: [String: String]] = [:]
    private(set) var errors: [String: ReaderError] = [:]
    private(set) var retrying: Set<String> = []
    private(set) var figures: [String: NSImage] = [:]
    @ObservationIgnored private var rendering: Set<String> = []
    /// The top page of the bilingual view (two-way: setting it scrolls there).
    var scrolledPage: Int? {
        didSet {
            guard let page = scrolledPage, page != oldValue else { return }
            if reader?.viewMode == .bilingual {
                reader?.pageChanged(page)
                remember(page: page)
                schedule()
            }
        }
    }
    /// The one-line bar above the page in Original view.
    private(set) var suggestion: DetectedLanguage?
    var showsSuggestion: Bool { suggestion != nil && reader?.viewMode == .original }

    // Private work.
    private var index: ParagraphIndex?
    /// Words read from scanned pages (v0.4): the paragraph reader builds those pages' paragraphs from them.
    private var recognizedLines: [Int: [RecognizedLine]] = [:]
    /// Bumped when a page's recognised lines arrive, so a paragraph load that started before them is thrown away.
    private var recognizedStamp: [Int: Int] = [:]
    private var pager: TranslationPager?
    private var pagerFingerprint = ""
    private var documentKeyValue: String?
    private var documentLanguage: DetectedLanguage = .other
    /// The first pages' text: resolves "Automatic" (into the app language, or the other one if already in it).
    private var documentSample = ""
    /// The language translated into now: this document's choice (or the Settings default), resolved.
    private(set) var targetLanguage = TranslationLanguage(AppLanguage.current.other)
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    private var onScreen: Set<Int> = []
    private struct PageJob {
        let token: UUID
        let task: Task<Void, Never>
    }
    private var pageTasks: [Int: PageJob] = [:]
    private var indexTask: Task<Void, Never>?
    private var setupTask: Task<TranslationPager?, Never>?
    /// Figure images kept for the pages on screen and this many pages around them.
    private static let figureMargin = 3
    private var scheduleTask: Task<Void, Never>?
    private var pendingStartPage: Int?
    private var loading: Set<Int> = []

    private var persists: Bool { !LaunchOptions.isDemo }
    private var pageCount: Int { reader?.pageCount ?? 0 }

    // MARK: Frozen entry points

    /// The PDF is open and unlocked (text index and prep exist): restore the remembered mode/position,
    /// decide whether to show the language suggestion bar.
    func documentDidLoad() {
        if LaunchOptions.demoBilingual { reader?.viewMode = .bilingual }
        Task { await restoreAndDetect() }
    }

    /// `ReaderModel.viewMode` changed (toolbar switch, View menu, ⌘⇧B, right-click, restore).
    func viewModeDidChange(_ mode: ReaderViewMode) {
        if let key = documentKeyValue, persists { UserDefaults.standard.set(mode.rawValue, forKey: "bilingual.mode.\(key)") }
        if mode == .bilingual {
            enter()
        } else {
            let page = scrolledPage ?? reader?.pageIndex ?? 0
            leave()
            if let target = reader?.pdf?.page(at: page) { reader?.pdfView?.go(to: target) }
        }
    }

    /// Right-click a page → "Read This Page Bilingual": start reading at that page (0-based).
    func start(atPage pageIndex: Int) {
        pendingStartPage = pageIndex
        if reader?.viewMode == .bilingual { scrolledPage = pageIndex }
    }

    /// The tab is closing: cancel translation work.
    func shutdown() {
        leave()
        updatesTask?.cancel()
    }

    // MARK: Suggestion bar

    func readBilingualFromSuggestion() {
        suggestion = nil
        reader?.viewMode = .bilingual
    }

    /// × on the bar: never ask again for this document.
    func dismissSuggestion() {
        suggestion = nil
        if let key = documentKeyValue, persists { UserDefaults.standard.set(true, forKey: "bilingual.dismissed.\(key)") }
    }

    private func restoreAndDetect() async {
        guard let reader, let textIndex = reader.textIndex else { return }
        let key = await reader.documentKey()
        documentKeyValue = key
        var sample = ""
        for i in 0..<min(reader.pageCount, 6) {
            sample += (await textIndex.pageText(i)) ?? ""
            if sample.count > 3_000 { break }
        }
        if !sample.isEmpty { // a scan has none yet: its recognised words may already have filled these in
            documentLanguage = Language.detect(sample)
            documentSample = sample
        }
        if let key { TranslationPreferences.shared.register(reader.session, documentKey: key) }
        applyLanguage()
        let defaults = UserDefaults.standard
        let dismissed = key.map { defaults.bool(forKey: "bilingual.dismissed.\($0)") } ?? false
        let differs: Bool = switch (documentLanguage, AppLanguage.current) {
        case (.english, .chinese), (.chinese, .english): true
        default: false
        }
        if differs, !dismissed, !LaunchOptions.demoBilingual, reader.viewMode == .original {
            withAnimation(Motion.quick) { suggestion = documentLanguage }
        }
        if persists, let key, reader.viewMode == .original, defaults.string(forKey: "bilingual.mode.\(key)") == ReaderViewMode.bilingual.rawValue {
            if pendingStartPage == nil, defaults.object(forKey: "bilingual.page.\(key)") != nil {
                pendingStartPage = defaults.integer(forKey: "bilingual.page.\(key)")
            }
            suggestion = nil
            reader.viewMode = .bilingual
        }
    }

    private func remember(page: Int) {
        if let key = documentKeyValue, persists { UserDefaults.standard.set(page, forKey: "bilingual.page.\(key)") }
    }

    // MARK: Translation language

    /// This document's choice (or the Settings default).
    var languageChoice: TranslationChoice { TranslationPreferences.shared.choice(forDocument: documentKeyValue) }

    /// The language button and the View menu: saved for this document; the visible page is translated again
    /// right away (or shown at once from the cache when this language was read before).
    func chooseLanguage(_ choice: TranslationChoice) {
        TranslationPreferences.shared.setChoice(choice, forDocument: documentKeyValue)
        applyLanguage()
    }

    /// ⌘⇧L: the other of the two most recent languages.
    var flipLanguage: TranslationLanguage? {
        TranslationRecents.flip(from: targetLanguage, recent: TranslationPreferences.shared.recent)
    }

    func flipToLastLanguage() {
        guard let other = flipLanguage else { return }
        chooseLanguage(.fixed(other))
    }

    /// "Other…" from the View menu: the toolbar button shows the small form.
    var askingOtherLanguage = false

    /// The saved choice may have changed (here, in Settings, or in another tab of the same document).
    func applyLanguage() {
        let choice = languageChoice
        // Automatic needs the document's language: wait for it (a page without a text layer keeps the default).
        if choice == .automatic, documentSample.isEmpty { return }
        let resolved = choice.resolve(for: documentSample)
        if reader?.viewMode == .bilingual { TranslationPreferences.shared.noteUsed(resolved) }
        guard resolved != targetLanguage else { return }
        targetLanguage = resolved
        for job in pageTasks.values { job.task.cancel() }
        pageTasks = [:]
        retrying = []
        errors = [:]
        translations = [:]
        guard let pager else { return schedule() }
        Task {
            await pager.setTarget(resolved)
            guard self.pager === pager, targetLanguage == resolved else { return }
            for page in paragraphs.keys {
                if let done = await pager.cached(page: page, language: resolved), targetLanguage == resolved {
                    translations[page] = done
                }
            }
            schedule()
        }
    }

    /// Live paragraphs: each one shows as soon as it has streamed in.
    private func receive(_ update: TranslationUpdate) {
        guard update.language == targetLanguage else { return }
        translations[update.page, default: [:]].merge(update.translations) { _, new in new }
        for id in update.translations.keys where errors[id] != nil { errors[id] = nil }
    }

    // MARK: Entering and leaving

    private func enter() {
        suggestion = nil
        applyLanguage()
        let page = min(max(pendingStartPage ?? reader?.pageIndex ?? 0, 0), max(pageCount - 1, 0))
        pendingStartPage = nil
        openIndex()
        scrolledPage = page
        reader?.pageChanged(page)
        schedule()
    }

    /// The paragraph reader parses the PDF, so it is built off the main thread.
    private func openIndex() {
        guard index == nil, indexTask == nil, let data = fileData else { return }
        indexTask = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { ParagraphIndex(data: data) }.value
            self?.index = made
            self?.indexTask = nil
            for (page, lines) in self?.recognizedLines ?? [:] { await self?.push(lines, page: page, to: made) }
            self?.schedule()
        }
    }

    /// A scanned page was read (or its words came from the cache): Bilingual shows that page as text, not as a picture.
    func recognized(_ lines: [RecognizedLine], page: Int) {
        recognizedLines[page] = lines
        recognizedStamp[page, default: 0] += 1
        // The first pages tell the document's language (Automatic waits for it).
        if !lines.isEmpty, page < 6, documentSample.count < 3_000 {
            documentSample += ScanText.assemble(lines) + "\n"
            documentLanguage = Language.detect(documentSample)
            applyLanguage()
        }
        guard let index else { return }
        Task { await push(lines, page: page, to: index) }
    }

    private func push(_ lines: [RecognizedLine], page: Int, to index: ParagraphIndex) async {
        await index.setRecognized(lines, page: page)
        guard self.index === index else { return }
        paragraphs[page] = nil
        for key in figures.keys where key.hasPrefix("p\(page)-") { figures[key] = nil }
        schedule()
    }

    private func leave() {
        scheduleTask?.cancel()
        for job in pageTasks.values { job.task.cancel() }
        pageTasks = [:]
        retrying = []
        if let pager { Task { await pager.cancelAll() } }
    }

    // MARK: Pages appearing

    func pageAppeared(_ page: Int) {
        onScreen.insert(page)
        schedule() // extraction and figures wait for the debounce: pages flying past cost nothing
    }

    func pageDisappeared(_ page: Int) {
        onScreen.remove(page)
        pruneFigures()
    }

    /// After the debounce: pages still on screen get their paragraphs and figures.
    private func loadOnScreen() {
        for page in onScreen.sorted() {
            if let found = paragraphs[page] { renderFigures(of: found) } else { loadParagraphs(page) }
        }
    }

    private func loadParagraphs(_ page: Int) {
        guard paragraphs[page] == nil, !loading.contains(page), let index else { return }
        loading.insert(page)
        let stamp = recognizedStamp[page]
        Task {
            let found = await index.paragraphs(page: page)
            guard stamp == recognizedStamp[page] else { // the page was read meanwhile: ask again for its words
                loading.remove(page)
                schedule()
                return
            }
            paragraphs[page] = found
            loading.remove(page)
            renderFigures(of: found)
            schedule()
        }
    }

    private func renderFigures(of found: [PageParagraph]) {
        guard let index else { return }
        for p in found where p.kind == .figure && figures[p.id] == nil && !rendering.contains(p.id) && onScreen.contains(p.pageIndex) {
            rendering.insert(p.id)
            Task {
                defer { rendering.remove(p.id) }
                guard onScreen.contains(p.pageIndex) else { return } // scrolled away while waiting
                guard let data = await index.renderRegion(page: p.pageIndex, rect: p.bounds), let image = NSImage(data: data) else { return }
                guard isNearScreen(p.pageIndex) else { return }
                figures[p.id] = image
            }
        }
    }

    private func isNearScreen(_ page: Int) -> Bool {
        guard let low = onScreen.min(), let high = onScreen.max() else { return false }
        return page >= low - Self.figureMargin && page <= high + Self.figureMargin
    }

    /// Figure images of pages far from the screen are dropped (they render again when the page returns).
    private func pruneFigures() {
        guard !figures.isEmpty else { return }
        for key in figures.keys {
            guard let page = Int(key.dropFirst().prefix(while: { $0 != "-" })), !isNearScreen(page) else { continue }
            figures[key] = nil
        }
    }

    // MARK: Translating

    /// Debounced: fast scrolling must not translate every page it flies past.
    private func schedule() {
        guard reader?.viewMode == .bilingual else { return }
        scheduleTask?.cancel()
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.loadOnScreen()
            await self?.translateWanted()
        }
    }

    private func translateWanted() async {
        guard reader?.viewMode == .bilingual, index != nil, let pager = await preparePager() else { return }
        let top = scrolledPage ?? 0
        var urgent = onScreen.union([top]).filter { $0 >= 0 && $0 < pageCount }.sorted()
        if urgent.count > 3 { urgent = Array(urgent.prefix(3)) } // pages are tall: never more than a few at once
        let ahead = TranslationPlan.lookAhead(after: urgent.last ?? top, pageCount: pageCount, count: pager.config.lookAhead)
        let wanted = Set(urgent + ahead)
        // Local: the pager lets a request that already started finish into its cache; only waiting pages drop out.
        for (page, job) in pageTasks where !wanted.contains(page) {
            job.task.cancel()
            pageTasks[page] = nil
        }
        for page in urgent { start(page, pager: pager) }
        var queue: [Int: [PageParagraph]] = [:]
        for page in ahead {
            loadParagraphs(page)
            if let found = paragraphs[page] { queue[page] = found }
        }
        await pager.prefetch(queue)
    }

    /// False for a paragraph already in the target language: it shows once, with no translation line.
    func needsTranslation(_ paragraph: PageParagraph) -> Bool { targetLanguage.needsTranslation(paragraph.text) }

    private func start(_ page: Int, pager: TranslationPager) {
        guard pageTasks[page] == nil, let found = paragraphs[page] else { return }
        let missing = found.filter {
            $0.kind != .figure && !$0.text.isEmpty && needsTranslation($0) && translations[page]?[$0.id] == nil
        }
        guard !missing.isEmpty, !missing.contains(where: { errors[$0.id] != nil }) else { return } // errors wait for Retry
        let token = UUID()
        pageTasks[page] = PageJob(token: token, task: Task { [weak self] in
            await self?.run(page: page, paragraphs: found, pager: pager, token: token)
        })
    }

    private func run(page: Int, paragraphs found: [PageParagraph], pager: TranslationPager, token: UUID) async {
        defer { if pageTasks[page]?.token == token { pageTasks[page] = nil } } // never clear a newer job's handle
        let language = targetLanguage
        do {
            let result = try await pager.translate(page: page, paragraphs: found)
            guard language == targetLanguage else { return } // switched meanwhile
            apply(result, page: page, paragraphs: found, failure: .emptyAnswer)
        } catch is CancellationError {
            // Parts that finished before the page scrolled away still show.
            if self.pager === pager, let done = await pager.cached(page: page, language: language), self.pager === pager,
               language == targetLanguage {
                translations[page, default: [:]].merge(done) { _, new in new }
            }
            if !Task.isCancelled { schedule() } // cancelled by someone else (shared work): ask again
            return
        } catch {
            let done = await pager.cached(page: page, language: language) ?? [:]
            guard language == targetLanguage else { return }
            apply(done, page: page, paragraphs: found, failure: error as? ReaderError ?? .other(error.localizedDescription))
        }
    }

    private func apply(_ result: [String: String], page: Int, paragraphs found: [PageParagraph], failure: ReaderError) {
        translations[page, default: [:]].merge(result) { _, new in new }
        for p in found where p.kind != .figure && !p.text.isEmpty && needsTranslation(p) {
            errors[p.id] = result[p.id] == nil ? failure : nil
        }
    }

    /// Retry one paragraph after an error.
    func retry(_ paragraph: PageParagraph) {
        guard let pager else { // setup failed earlier: clear this page's errors and try the whole page again
            for p in paragraphs[paragraph.pageIndex] ?? [] { errors[p.id] = nil }
            schedule()
            return
        }
        guard !retrying.contains(paragraph.id) else { return }
        retrying.insert(paragraph.id)
        errors[paragraph.id] = nil
        let language = targetLanguage
        Task {
            defer { retrying.remove(paragraph.id) }
            do {
                let result = try await pager.translate(page: paragraph.pageIndex, paragraphs: [paragraph])
                guard language == targetLanguage else { return }
                translations[paragraph.pageIndex, default: [:]].merge(result) { _, new in new }
                if result[paragraph.id] == nil { errors[paragraph.id] = .emptyAnswer }
            } catch is CancellationError {
                return
            } catch {
                errors[paragraph.id] = error as? ReaderError ?? .other(error.localizedDescription)
            }
        }
    }

    /// The pager for the current model and settings (kept, with its cache, while they stay the same).
    /// Concurrent callers share one setup.
    private func preparePager() async -> TranslationPager? {
        if let setupTask { return await setupTask.value }
        let task = Task { await self.buildPager() }
        setupTask = task
        let result = await task.value
        if setupTask == task { setupTask = nil }
        return result
    }

    /// A local translation request went out (`true`) or is over (`false`): counted with the user's requests.
    @Sendable nonisolated private static func translationActivity(_ busy: Bool) async {
        await MainActor.run {
            if busy { UserRequests.shared.begin() } else { UserRequests.shared.end() }
        }
    }

    private func buildPager() async -> TranslationPager? {
        let settings = SettingsStore.shared
        guard settings.isConfigured else { return nil } // the top bar says so; no per-paragraph errors
        // The language isn't part of it: one pager keeps a cache per language.
        let fingerprint = "\(settings.provider.rawValue)|\(settings.modelLabel)"
        let glossary = await reader?.documentPrep?.snapshot()?.overview
        if let pager, fingerprint == pagerFingerprint {
            await pager.setGlossary(glossary)
            await pager.setTarget(targetLanguage)
            return pager
        }
        if let old = pager { await old.cancelAll() }
        translations = [:]
        errors = [:]
        do {
            let setup = try await settings.makeProvider()
            let new = TranslationPager(config: TranslationPagerConfig(
                provider: setup.provider, target: targetLanguage, glossary: glossary, budget: setup.budget,
                isLocal: settings.provider.isLocal || LaunchOptions.isDemo, thinks: ModelTraits.thinks(settings.modelLabel),
                // A local model answers one request at a time: translating counts as busy, so prep steps aside.
                activity: settings.provider.isLocal ? Self.translationActivity : nil))
            pager = new
            pagerFingerprint = fingerprint
            updatesTask?.cancel()
            updatesTask = Task { [weak self] in
                for await update in new.updates {
                    guard let self, self.pager === new else { return }
                    self.receive(update)
                }
            }
            return new
        } catch {
            let failure = error as? ReaderError ?? .other(error.localizedDescription)
            for found in paragraphs.values {
                for p in found where p.kind != .figure && !p.text.isEmpty { errors[p.id] = failure }
            }
            return nil
        }
    }

    // MARK: Clicks and selection

    /// A click on a paragraph (not a selection): the same spot in the original.
    func openInOriginal(_ p: PageParagraph) {
        guard let reader else { return }
        if p.kind == .figure {
            reader.revealArea(pageIndex: p.pageIndex, rect: p.bounds)
            return
        }
        reader.viewMode = .original
        if let range = p.range, let handle = reader.handle {
            reader.reveal(QuoteMatch(document: handle, pageIndex: p.pageIndex, location: range.location, length: range.length))
        } else {
            reader.revealPage(p.pageIndex)
        }
    }

    /// Keys typed while a paragraph has focus: Esc clears the quote (or stops a stream); plain typing goes to the
    /// composer, like in the PDF view. Returns true when handled.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let session = reader?.session else { return false }
        if event.keyCode == 53 {
            guard session.canEscape else { return false }
            session.escape()
            return true
        }
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option, .function]
        if session.quote != nil, event.modifierFlags.isDisjoint(with: blocked),
           let chars = event.characters, !chars.isEmpty, chars != " ", chars != "\t",
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
            session.typeAhead = TypeAhead(text: chars)
            return true
        }
        return false
    }

    /// Text selected in this view becomes the quote, like a selection in the PDF.
    func selected(_ text: String, page: Int) {
        reader?.selectionChanged(text: text, pageIndex: page)
    }
}
