import AppKit
import PDFKit
import ReaderCore
import SwiftUI

// OWNER: Worker L (Stage 3), incl. ReaderCommands. Keep the Worker B hooks marked "B hook" exactly as they are
// (specs/stage3-interfaces.md §3).

struct ReaderWindow: View {
    let file: PDFFile
    var url: URL?
    @State private var model = ReaderModel()
    @State private var password = ""
    /// Large books: chapter i of n while the file is laid out into pages.
    @State private var opened: (Int, Int)?
    @FocusState private var searchFocused: Bool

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
                // T hook (Stage 4, Worker 4): page thumbnails sidebar button.
                ToolbarItem(placement: .navigation) {
                    Button { withAnimation(Motion.panel) { model.thumbnailsOpen.toggle() } } label: {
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
                    // Always shown so the toolbar never shifts; greyed out in Original (owner decision 2026-12-10).
                    TranslationLanguageButton(model: model.bilingual)
                        .disabled(model.viewMode != .bilingual || model.loadState != .ready)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    // B hook: box button.
                    Toggle(isOn: Binding(get: { model.box.isArmed },
                                         set: { if $0 { model.beginBoxSelection() } else { model.box.cancel() } })) {
                        Label(L10n.tr("Box and Ask"), systemImage: "rectangle.dashed")
                    }
                    .toggleStyle(.button)
                        .help(L10n.tr("Draw a box on the page and ask about it (or \u{2325}-drag)"))
                        .disabled(model.loadState != .ready)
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
                ToolbarItem(placement: .primaryAction) {
                    Button { toggleSidebar() } label: { Label(L10n.tr("AI Sidebar"), systemImage: "sidebar.trailing") }
                        .help(L10n.tr("Show or hide the AI sidebar (\u{21E7}\u{2318}A)"))
                }
            }
            .searchable(text: $model.searchText, placement: .toolbar, prompt: L10n.tr("Search"))
            .searchFocused($searchFocused)
            // Edit › Find › Find… (⌘F) of this window: into the toolbar search field.
            .onReceive(NotificationCenter.default.publisher(for: .glossarFocusSearch)) { note in
                if (note.object as AnyObject?) === model { searchFocused = true }
            }
            .onSubmit(of: .search) { model.runSearch() }
            .onChange(of: model.searchText) { _, new in if new.isEmpty { model.clearSearch() } }
            .alert(L10n.tr("Go to Page"), isPresented: $model.showGoTo) {
                TextField(L10n.tr("Page number"), text: $model.goToText)
                Button(L10n.tr("Go")) { model.goToPage() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            }
            .focusedSceneValue(model)
            .background(WindowAccessor { model.attach($0); localizeSearchField(in: $0) })
            .onChange(of: model.sidebarOpen) { _, open in
                if open && model.session.quote != nil { model.focusComposerToken += 1 }
            }
            .task {
                guard model.pdf == nil else { return }  // a re-run must never blank a window that already loaded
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
            // T hook (Stage 4, Worker 4): thumbnails on the left, like Preview.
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
                        .overlay { BoxAskOverlay(model: model) } // B hook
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

    private func toggleSidebar() {
        // Reduce Motion: the inspector can't cross-fade, so it appears at once (D13).
        withAnimation(Motion.reduce ? nil : Motion.panel) {
            model.sidebarOpen.toggle()
        }
    }
}

struct ReaderCommands: Commands {
    @FocusedValue(ReaderModel.self) private var model

    var body: some Commands {
        // S6 hooks (Step 0): Open Web Page… (Worker 3) and Share… (Worker 2) in the File menu.
        CommandGroup(after: .newItem) {
            Button(L10n.tr("Open Web Page\u{2026}")) { WebPageOpener.promptForURL() }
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
            // T hook (Stage 4, Worker 4).
            Button((model?.thumbnailsOpen ?? false) ? L10n.tr("Hide Thumbnails") : L10n.tr("Show Thumbnails")) {
                withAnimation(Motion.panel) { model?.thumbnailsOpen.toggle() }
            }
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(model?.loadState != .ready || (model?.pageCount ?? 0) <= 1)
            Button((model?.sidebarOpen ?? true) ? L10n.tr("Hide AI Sidebar") : L10n.tr("Show AI Sidebar")) {
                withAnimation(Motion.reduce ? nil : Motion.panel) { model?.sidebarOpen.toggle() } // same as the toolbar button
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
            // B hook: box menu item.
            Button(L10n.tr("Box and Ask")) { model?.beginBoxSelection() }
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
