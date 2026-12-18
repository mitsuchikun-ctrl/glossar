import AppKit
import PDFKit
import ReaderCore
import SwiftUI

struct ReaderWindow: View {
    let file: PDFFile
    var url: URL?
    @State private var model = ReaderModel()
    @State private var password = ""
    /// Large books: chapter i of n while the file is laid out into pages.
    @State private var opened: (Int, Int)?
    @FocusState private var searchFocused: Bool
    @State private var searchExpanded = false

    var body: some View {
        @Bindable var model = model
        content
            .frame(minWidth: 760, minHeight: 500)
            .inspector(isPresented: $model.sidebarOpen) {
                SidebarView(model: model)
                    .inspectorColumnWidth(min: 280, ideal: 340, max: 480)
            }
            .onDrop(of: [.url], isTargeted: nil) { providers in
                // A link dragged from a browser opens as a web page.
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        if WebPageOpener.canOpen(url) {
                            WebPageOpener.open(url: url)
                        } else if url.isFileURL {
                            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
                        }
                    }
                }
                return true
            }
            .navigationSubtitle(model.loadState == .ready && model.pageCount > 0 ? L10n.tr("Page %d of %d", model.pageIndex + 1, model.pageCount) : "")
            .toolbar {
                // Page thumbnails sidebar button.
                ToolbarItem(placement: .navigation) {
                    Button { withAnimation(Motion.reduce ? nil : Motion.panel) { model.thumbnailsOpen.toggle() } } label: {
                        Label(L10n.tr("Thumbnails"), systemImage: "sidebar.leading")
                    }
                    .help(L10n.tr("Show or hide page thumbnails (\u{2325}\u{2318}2)"))
                    .disabled(model.loadState != .ready || model.pageCount <= 1)
                }
                // One group: 原文 | 双语 and, in bilingual mode, the language button read as one control.
                ToolbarItemGroup(placement: .navigation) {
                    Picker(L10n.tr("View"), selection: $model.viewMode) {
                        Text(L10n.tr("Original")).tag(ReaderViewMode.original)
                            .accessibilityLabel(L10n.tr("Original"))
                        Text(L10n.tr("Bilingual")).tag(ReaderViewMode.bilingual)
                            .accessibilityLabel(L10n.tr("Bilingual"))
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.titleOnly)
                    .accessibilityLabel(L10n.tr("View"))
                    .help(L10n.tr("Original or bilingual reading (\u{21E7}\u{2318}B)"))
                    .disabled(model.loadState != .ready)
                    .helperAnchor(.bilingualButton)
                    // Only while Bilingual is on (D17, owner decision 2026-12-11): the layout choice, then the language.
                    if model.viewMode == .bilingual {
                        layoutMenu
                            .disabled(model.loadState != .ready)
                            .helperAnchor(.bilingualLayout)
                        TranslationLanguageButton(model: model.bilingual)
                            .disabled(model.loadState != .ready)
                            .helperAnchor(.bilingualLanguage)
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    // Zoom −/+ as one control, like Preview.
                    ControlGroup {
                        Button { model.zoomOut() } label: { Label(L10n.tr("Zoom Out"), systemImage: "minus.magnifyingglass") }
                            .help(L10n.tr("Zoom Out (\u{2318}\u{2212})"))
                        Button { model.zoomIn() } label: { Label(L10n.tr("Zoom In"), systemImage: "plus.magnifyingglass") }
                            .help(L10n.tr("Zoom In (\u{2318}+)"))
                    }
                }
                // Web pages: back to the original, on the right before the sidebar button (owner decision 2026-12-10).
                if model.loadState == .ready, let pdf = model.pdf, let source = WebPageOpener.sourceURL(of: pdf) {
                    ToolbarItem(placement: .primaryAction) {
                        Button { NSWorkspace.shared.open(source) } label: {
                            Label(L10n.tr("Open in Browser"), systemImage: "safari")
                        }
                        .help(source.absoluteString)
                    }
                }
                // Box and Ask (v0.4: back in the toolbar, next to the AI sidebar button). Works with the sidebar closed.
                ToolbarItem(placement: .primaryAction) {
                    Button { model.beginBoxSelection() } label: {
                        Label(L10n.tr("Box and Ask"), systemImage: "viewfinder")
                            .foregroundStyle(model.box.isArmed ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    }
                    .help(L10n.tr("Box and Ask"))
                    .accessibilityValue(model.box.isArmed ? L10n.tr("On") : "")
                    .disabled(model.loadState != .ready)
                    .helperAnchor(.toolbarBox)
                }
                ToolbarItem(placement: .primaryAction) {
                    // A quote waiting while the sidebar is closed: the button takes the accent colour, the
                    // quiet answer to a selection that U5 won't force the sidebar open for.
                    let quoteWaiting = !model.sidebarOpen && model.session.quote != nil
                    Button { toggleSidebar() } label: {
                        Label(L10n.tr("AI Sidebar"), systemImage: "sidebar.trailing")
                            .foregroundStyle(quoteWaiting ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    }
                    .help(quoteWaiting ? L10n.tr("A quote is waiting. Show the AI sidebar (\u{21E7}\u{2318}A)")
                                       : L10n.tr("Show or hide the AI sidebar (\u{21E7}\u{2318}A)"))
                    .accessibilityValue(quoteWaiting ? L10n.tr("Quote waiting") : "")
                    .helperAnchor(.sidebarToggle) //
                }
                // D17: search is a magnifier until used or ⌘F, then a compact field (SwiftUI's minimised
                // search toolbar behaviour isn't available on macOS).
                ToolbarItem(placement: .primaryAction) {
                    if searchExpanded || !model.searchText.isEmpty {
                        TextField(L10n.tr("Search"), text: $model.searchText, prompt: Text(L10n.tr("Search")))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                            .focused($searchFocused)
                            .onSubmit { model.runSearch() }
                            .onExitCommand { model.searchText = ""; searchExpanded = false }
                            .accessibilityLabel(L10n.tr("Search"))
                    } else {
                        Button { openSearch() } label: { Label(L10n.tr("Search"), systemImage: "magnifyingglass") }
                            .help(L10n.tr("Search (\u{2318}F)"))
                            .disabled(model.loadState != .ready)
                    }
                }
            }
            // Edit › Find › Find… (⌘F) of this window: open and focus the search field.
            .onReceive(NotificationCenter.default.publisher(for: .glossarFocusSearch)) { note in
                if (note.object as AnyObject?) === model { openSearch() }
            }
            .onChange(of: searchFocused) { _, focused in
                if !focused, model.searchText.isEmpty { searchExpanded = false }
            }
            .onChange(of: model.searchText) { _, new in if new.isEmpty { model.clearSearch() } }
            .alert(L10n.tr("Go to Page"), isPresented: $model.showGoTo) {
                TextField(L10n.tr("Page number"), text: $model.goToText)
                Button(L10n.tr("Go")) { model.goToPage() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            }
            .sheet(isPresented: $model.showsWebPrompt) {
                WebAddressSheet(isPresented: $model.showsWebPrompt, start: model.webPromptStart)
            }
            .focusedSceneValue(model)
            .background(WindowAccessor { model.attach($0); localizeSearchField(in: $0) })
            .onChange(of: model.sidebarOpen) { _, open in
                if open && model.session.quote != nil { model.focusComposerToken += 1 }
                if open {
                    // A quote that was already waiting counts as "selected" for the tour (it can't be selected twice).
                    if model.session.quote != nil { HelperModel.shared.notify(.textSelected) }
                    HelperModel.shared.notify(.sidebarOpened)
                }
            }
            // the "Set up AI" helper's first-launch start and the events that move its tour on.
            .helperOverlay(HelperModel.shared)
            .onChange(of: model.loadState == .ready) { _, ready in
                guard ready else { return }
                HelperModel.shared.documentDidOpen()
                HelperModel.shared.notify(.documentOpened)
            }
            // Every new selection counts, also one that replaces an earlier quote (the tour must never wait forever).
            .onChange(of: model.session.quote) { _, quote in
                if quote != nil { HelperModel.shared.notify(.textSelected) }
            }
            .onChange(of: model.session.messages.count) { old, new in
                if new > old { HelperModel.shared.notify(.questionAsked) }
                if old < Self.longChat, new >= Self.longChat { HelperModel.shared.notify(.chatGrewLong) }
            }
            .onChange(of: model.session.isStreaming) { _, streaming in
                guard !streaming, let last = model.session.messages.last, last.role == .assistant, case .done = last.state else { return }
                HelperModel.shared.notify(.answerShown)
            }
            .onChange(of: model.viewMode) { _, mode in
                if mode == .bilingual { HelperModel.shared.notify(.bilingualShown) }
            }
            // Typing on the page with a quote waiting goes into the Ask box (U2): a closed sidebar opens for it.
            .onChange(of: model.session.typeAhead) { _, typed in
                guard typed != nil, !model.sidebarOpen else { return }
                withAnimation(Motion.reduce ? nil : Motion.panel) { model.sidebarOpen = true }
            }
            .task {
                guard model.pdf == nil else { return } // a re-run must never blank a window that already loaded
                model.fileName = url?.lastPathComponent
                model.fileURL = url
                var data = file.data
                if file.format != .pdf {
                    // Word / EPUB: laid out into PDF pages in memory (IDEAS §7, approach A).
                    model.loadState = .converting
                    do {
                        data = try await DocumentConverter.pdfData(from: file.data, format: file.format) { opened = ($0, $1) }
                    } catch {
                        model.loadState = .unconvertible((error as? ConversionError ?? .unreadable).message)
                        return
                    }
                    model.loadState = .loading
                }
                model.bilingual.fileData = data
                model.load(data: data)
            }
    }

    /// The chat counts as long past this many messages (the guide may offer Clear Chat).
    private static let longChat = 20

    /// Interleaved (under each paragraph) or Side by Side: one small menu beside the Bilingual control.
    private var layoutMenu: some View {
        let bilingual = model.bilingual
        return Menu {
            Picker(L10n.tr("Layout"), selection: Binding(get: { bilingual.layout }, set: { bilingual.chooseLayout($0) })) {
                Text(L10n.tr("Interleaved")).tag(BilingualLayout.interleaved)
                Text(L10n.tr("Side by Side")).tag(BilingualLayout.sideBySide)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: bilingual.layout == .sideBySide ? "rectangle.split.2x1" : "text.alignleft")
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help(L10n.tr("Layout: translation under each paragraph, or side by side"))
        .accessibilityLabel(L10n.tr("Layout"))
        .accessibilityValue(bilingual.layout == .sideBySide ? L10n.tr("Side by Side") : L10n.tr("Interleaved"))
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            Color.clear
        case .converting:
            ProgressView(opened.map { L10n.tr("Opening\u{2026} %d of %d", $0.0, $0.1) } ?? L10n.tr("Opening\u{2026}"))
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unconvertible(let message):
            ContentUnavailableView(L10n.tr("Can\u{2019}t open this file"), systemImage: "doc.badge.ellipsis",
                                   description: Text(message))
        case .corrupt:
            ContentUnavailableView(L10n.tr("Can\u{2019}t open this file"), systemImage: "doc.badge.ellipsis",
                                   description: Text(L10n.tr("It isn\u{2019}t a valid PDF.")))
        case .locked:
            VStack(spacing: 12) {
                Image(systemName: "lock").font(.largeTitle).foregroundStyle(.secondary)
                Text(L10n.tr("This PDF is locked")).font(.headline)
                SecureField(L10n.tr("Password"), text: $password)
                    .frame(width: 220)
                    .onSubmit { model.unlock(password) }
                if model.unlockFailed { Text(L10n.tr("That password didn\u{2019}t work.")).font(.callout).foregroundStyle(.secondary) }
                Button(L10n.tr("Unlock")) { model.unlock(password) }.keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            // Thumbnails on the left, like Preview.
            HStack(spacing: 0) {
                // One-page files never show thumbnails, like Preview (owner decision 2026-12-10).
                if model.thumbnailsOpen && model.pageCount > 1 {
                    // Sidebar and its one hairline move as one piece, so no seam is left behind mid-transition.
                    HStack(spacing: 0) {
                        ThumbnailSidebar(model: model)
                            .frame(width: 150)
                        Divider()
                    }
                    .transition(Motion.reduce ? .opacity : .move(edge: .leading))
                }
                readyContent
            }
        }
    }

    private var readyContent: some View {
            VStack(spacing: 0) {
                if model.bilingual.showsSuggestion {
                    LanguageSuggestionBar(model: model.bilingual)
                        .transition(.opacity)
                }
                // The PDF view stays alive under the bilingual view, so the Original position is kept.
                ZStack {
                    let original = model.viewMode == .original
                    PDFKitView(model: model)
                        .overlay { BoxAskOverlay(model: model) }
                        .opacity(original ? 1 : 0)
                        .allowsHitTesting(original)
                        .accessibilityHidden(!original)
                    if model.viewMode == .bilingual {
                        BilingualReaderView(model: model)
                            .transition(.opacity)
                    }
                }
            }
            .animation(Motion.quick, value: model.viewMode)
            .helperAnchor(.documentPage) //
    }

    /// The toolbar search field's placeholder and accessibility label follow the app language, not the Mac's.
    private func localizeSearchField(in window: NSWindow) {
        func find(_ view: NSView) -> [NSSearchField] {
            (view as? NSSearchField).map { [$0] } ?? view.subviews.flatMap(find)
        }
        DispatchQueue.main.async {
            guard let root = window.contentView?.superview else { return }
            for field in find(root) {
                field.placeholderString = L10n.tr("Search")
                field.setAccessibilityLabel(L10n.tr("Search"))
            }
        }
    }

    /// Shows the compact search field and puts the cursor in it (toolbar magnifier and ⌘F).
    private func openSearch() {
        searchExpanded = true
        DispatchQueue.main.async { searchFocused = true }
    }

    private func toggleSidebar() {
        // Reduce Motion: the inspector can't cross-fade, so it appears at once (D13).
        withAnimation(Motion.reduce ? nil : Motion.panel) {
            model.sidebarOpen.toggle()
        }
    }
}

struct ReaderCommands: Commands {
    @FocusedValue(ReaderModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        // Open Web Page… and Share… in the File menu.
        CommandGroup(after: .newItem) {
            Button(L10n.tr("Open Web Page\u{2026}")) {
                if let model { model.webPromptStart = nil; model.showsWebPrompt = true } else { WebPageOpener.promptForURL() }
            }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .importExport) {
            Button(L10n.tr("Share\u{2026}")) { if let model { ShareCommands.shareDocument(model) } }
                .disabled(model?.loadState != .ready)
        }
        CommandGroup(after: .newItem) {
            // Tabs: ⌘T opens the Open panel; the file arrives as a new tab of this window. ⌘O does the same.
            Button(L10n.tr("New Tab")) { NSDocumentController.shared.openDocument(nil) }
                .keyboardShortcut("t", modifiers: .command)
        }
        CommandGroup(after: .sidebar) {
            Button((model?.thumbnailsOpen ?? false) ? L10n.tr("Hide Thumbnails") : L10n.tr("Show Thumbnails")) {
                model?.thumbnailsOpen.toggle() // menu/keyboard: instant
            }
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(model?.loadState != .ready || (model?.pageCount ?? 0) <= 1)
            Button((model?.sidebarOpen ?? false) ? L10n.tr("Hide AI Sidebar") : L10n.tr("Show AI Sidebar")) {
                model?.sidebarOpen.toggle() // menu/keyboard: instant
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(model == nil)
            Divider()
            Toggle(L10n.tr("Original"), isOn: Binding(get: { model?.viewMode == .original }, set: { _ in model?.viewMode = .original }))
                .disabled(model?.loadState != .ready)
            Toggle(L10n.tr("Bilingual"), isOn: Binding(get: { model?.viewMode == .bilingual }, set: { model?.viewMode = $0 ? .bilingual : .original }))
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(model?.loadState != .ready)
            Toggle(L10n.tr("Interleaved"), isOn: Binding(get: { model?.bilingual.layout == .interleaved }, set: { _ in model?.bilingual.chooseLayout(.interleaved) }))
                .disabled(model?.loadState != .ready)
            Toggle(L10n.tr("Side by Side"), isOn: Binding(get: { model?.bilingual.layout == .sideBySide }, set: { _ in model?.bilingual.chooseLayout(.sideBySide) }))
                .disabled(model?.loadState != .ready)
            Menu(L10n.tr("Translate Into")) {
                if let bilingual = model?.bilingual { TranslationLanguageItems(model: bilingual) }
            }
            .disabled(model?.viewMode != .bilingual || model?.loadState != .ready)
            Button(model?.bilingual.flipLanguage.map { L10n.tr("Switch to %@", $0.nativeName) } ?? L10n.tr("Switch to Last Language")) {
                model?.bilingual.flipToLastLanguage()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(model?.viewMode != .bilingual || model?.bilingual.flipLanguage == nil)
            Divider()
            // ⌘= is handled in AppDelegate (a menu item can have only one key equivalent).
            Button(L10n.tr("Zoom In")) { model?.zoomIn() }.keyboardShortcut("+", modifiers: .command).disabled(model == nil)
            Button(L10n.tr("Zoom Out")) { model?.zoomOut() }.keyboardShortcut("-", modifiers: .command).disabled(model == nil)
            Button(L10n.tr("Actual Size")) { model?.actualSize() }.keyboardShortcut("0", modifiers: .command).disabled(model == nil)
        }
        // One Find menu of our own: the system one also claimed ⌘G (two items, one key) and its Find… never
        // reached the toolbar search field.
        CommandGroup(replacing: .textEditing) {
            Menu(L10n.tr("Find")) {
                Button(L10n.tr("Find\u{2026}")) {
                    if let model { NotificationCenter.default.post(name: .glossarFocusSearch, object: model) }
                }
                .keyboardShortcut("f", modifiers: .command).disabled(model == nil)
                Button(L10n.tr("Find Next")) { model?.findNext() }.keyboardShortcut("g", modifiers: .command).disabled(model == nil)
                Button(L10n.tr("Find Previous")) { model?.findPrevious() }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model == nil)
            }
        }
        // Two separate guides, each restartable (owner decision 2026-12-11).
        CommandGroup(before: .help) {
            Button(L10n.tr("Restart User Guide")) { HelperModel.shared.startReadingTour() }
            Button(L10n.tr("Restart AI Setup Guide")) { HelperModel.shared.startSetUpAI() }
            Divider()
        }
        CommandMenu(L10n.tr("Go")) {
            Button(L10n.tr("Go to Page\u{2026}")) { model?.goToText = ""; model?.showGoTo = true }
                .keyboardShortcut("g", modifiers: [.command, .option]).disabled(model == nil)
        }
        CommandMenu(L10n.tr("AI")) {
            Button(L10n.tr("Translate Quote")) { model?.session.send(.translate) }
                .keyboardShortcut("t", modifiers: [.control, .command])
                .disabled(model?.session.canUseQuote != true)
            Button(L10n.tr("Explain Quote")) { model?.session.send(.explain) }
                .keyboardShortcut("e", modifiers: [.control, .command])
                .disabled(model?.session.canUseQuote != true)
            // Box menu item (the toolbar button does the same).
            Button(L10n.tr("Box and Ask")) { model?.beginBoxSelection() }
                .keyboardShortcut("b", modifiers: [.control, .command])
                .disabled(model?.loadState != .ready)
            // U11: the same entry point as the opening card's Summarize button; the sidebar opens first, at once.
            Button(L10n.tr("Summarize Document")) {
                guard let model else { return }
                // No model chosen yet: the way forward is Settings (Model tab), not a dead menu item.
                guard SettingsStore.shared.isConfigured else { openSettings(); return }
                if !model.sidebarOpen { model.sidebarOpen = true }
                model.session.askDocumentSummary()
            }
            .disabled(model?.loadState != .ready || model?.hasTextLayer != true)
            // Notes stay reachable with the sidebar closed (U18).
            Button(L10n.tr("Show Notes")) {
                guard let model else { return }
                if !model.sidebarOpen { model.sidebarOpen = true }
                model.showsNotes = true
            }
            .keyboardShortcut("n", modifiers: [.control, .command])
            .disabled(model?.loadState != .ready)
            Divider()
            Button(L10n.tr("Stop")) { model?.session.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(model?.session.isStreaming != true)
            // No confirmation: the composer offers "Chat cleared · Undo" for a few seconds.
            Button(L10n.tr("Clear Chat")) { model?.session.clear() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model == nil || model?.session.messages.isEmpty == true)
        }
    }
}

extension Notification.Name {
    /// Edit › Find › Find…: the window whose model is the object focuses its search field.
    static let glossarFocusSearch = Notification.Name("Glossar.focusSearch")
}
