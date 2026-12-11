import AppKit
import ReaderCore
import SwiftUI

// OWNER: Worker L. The document area in bilingual mode.

struct BilingualReaderView: View {
    let model: ReaderModel

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var bilingual = model.bilingual
        VStack(spacing: 0) {
            if bilingual.needsModel {
                NeedsModelBar(openSettings: { openSettings() })
            }
            pages(bilingual)
        }
        .onChange(of: bilingual.needsModel) { _, needs in
            if !needs { bilingual.modelChosen() }
        }
        // Settings → Translate into, or another tab of the same document, changed the language.
        .onChange(of: bilingual.languageChoice) { bilingual.applyLanguage() }
    }

    private func pages(_ current: BilingualModel) -> some View {
        @Bindable var bilingual = current
        return ScrollView {
            LazyVStack(spacing: 28) {
                ForEach(0..<model.pageCount, id: \.self) { page in
                    BilingualPageView(model: bilingual, page: page)
                        .id(page)
                }
            }
            .frame(maxWidth: .infinity) // fill the width so the centred column stays centred, like Original
            .scrollTargetLayout()
            .padding(.vertical, 24)
            .padding(.horizontal, 48)
        }
        .scrollPosition(id: $bilingual.scrolledPage, anchor: .top)
        // Follows Light/Dark with the system, like the rest of the window.
        .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: []) // never under the toolbar or the translucent sidebar
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bilingual.viewWidthChanged($0) }
    }
}

/// One page: its "Page N" separator and its paragraphs.
private struct BilingualPageView: View {
    let model: BilingualModel
    let page: Int

    var body: some View {
        let found = model.paragraphs[page]
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Rectangle().fill(.separator).frame(height: 0.5)
                Text(L10n.tr("Page %d", page + 1)).font(.caption).foregroundStyle(.tertiary)
                Rectangle().fill(.separator).frame(height: 0.5)
            }
            .frame(maxWidth: columnWidth)
            .frame(maxWidth: .infinity, alignment: .center)
            if let found {
                VStack(alignment: .center, spacing: 20) {
                    ForEach(found) { p in
                        ParagraphPair(model: model, paragraph: p)
                    }
                }
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Color.clear.frame(height: 200)
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { model.pageAppeared(page) }
        .onDisappear { model.pageDisappeared(page) }
    }

    /// Interleaved text keeps a book measure (~66 characters a line); side by side needs room for two columns.
    private var columnWidth: CGFloat { model.effectiveLayout == .interleaved ? 640 : 1_040 }
}

/// A paragraph and its translation (below it, or beside it).
private struct ParagraphPair: View {
    let model: BilingualModel
    let paragraph: PageParagraph

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if paragraph.kind == .figure {
            FigureView(model: model, paragraph: paragraph)
        } else {
            HStack(alignment: .top, spacing: 4) {
                content
                Button { model.openInOriginal(paragraph) } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.callout.weight(.semibold))
                        .frame(width: 22, height: 22)
                        .background(.quaternary, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
                .help(L10n.tr("Show in Original"))
                .accessibilityLabel(L10n.tr("Show in Original"))
                .opacity(hovering ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: L10n.tr("Show in Original")) { model.openInOriginal(paragraph) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.effectiveLayout == .interleaved {
            VStack(alignment: .leading, spacing: 6) {
                original
                translation
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 32) {
                original.frame(maxWidth: .infinity, alignment: .leading)
                translation.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var original: some View {
        ParagraphText(text: paragraph.text, heading: paragraph.kind == .heading, secondary: false, scale: model.textScale,
                      onKey: { model.handleKey($0) },
                      onClick: { model.openInOriginal(paragraph) },
                      onSelect: { model.selected($0, page: paragraph.pageIndex) })
    }

    @ViewBuilder
    private var translation: some View {
        if !model.needsTranslation(paragraph) {
            EmptyView()
        } else if let text = model.translations[paragraph.pageIndex]?[paragraph.id] {
            ParagraphText(text: text, heading: paragraph.kind == .heading, secondary: true, scale: model.textScale,
                          onKey: { model.handleKey($0) },
                          onClick: { model.openInOriginal(paragraph) },
                          onSelect: { model.selected($0, page: paragraph.pageIndex) })
        } else if model.needsModel {
            EmptyView() // the bar on top says what to do
        } else if let error = model.errors[paragraph.id], !model.retrying.contains(paragraph.id) {
            HStack(spacing: 8) {
                Text(error.localizedMessage).font(.callout).foregroundStyle(.secondary)
                Button(L10n.tr("Retry")) { model.retry(paragraph) }
                    .actionLink()
            }
        } else {
            Text(L10n.tr("Translating\u{2026}")).font(.callout).foregroundStyle(.tertiary)
        }
    }
}

/// A table, chart or picture: an image of that part of the page, not translated.
private struct FigureView: View {
    let model: BilingualModel
    let paragraph: PageParagraph

    var body: some View {
        Group {
            if let image = model.figures[paragraph.id] {
                Button { model.openInOriginal(paragraph) } label: {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: image.size.width / 2)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator, lineWidth: 0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Click to see it in the original"))
                .accessibilityLabel(L10n.tr("Table or figure"))
                .accessibilityHint(L10n.tr("Shows it in the original"))
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(height: 80)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityLabel(L10n.tr("Table or figure"))
    }
}

/// No model chosen: one quiet line on top of the bilingual view (same look as the suggestion bar).
private struct NeedsModelBar: View {
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(L10n.tr("Choose a model to translate.")).foregroundStyle(.secondary)
            Button(L10n.tr("Open Settings\u{2026}"), action: openSettings)
                .actionLink()
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The quiet line above the page in Original view.
struct LanguageSuggestionBar: View {
    let model: BilingualModel

    var body: some View {
        HStack(spacing: 10) {
            Text(model.suggestion == .chinese ? L10n.tr("This document is in Chinese.") : L10n.tr("This document is in English."))
                .foregroundStyle(.secondary)
            Button(L10n.tr("Read Bilingual")) { model.readBilingualFromSuggestion() }
                .actionLink()
            Spacer(minLength: 0)
            Button { model.dismissSuggestion() } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Don\u{2019}t suggest this again for this document"))
            .accessibilityLabel(L10n.tr("Dismiss"))
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: Text

/// Read-only, selectable paragraph text. SwiftUI `Text` can't say what is selected; this reports the selection
/// (it becomes the quote) and a ⌘-click (it jumps to that spot in the original).
private struct ParagraphText: NSViewRepresentable {
    let text: String
    let heading: Bool
    let secondary: Bool
    let scale: Double
    var onKey: (NSEvent) -> Bool
    var onClick: () -> Void
    var onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ClickTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = ClickTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: ClickTextView, context: Context) {
        let c = context.coordinator
        c.onSelect = onSelect
        view.onClick = onClick
        view.onKey = onKey
        apply(to: view, coordinator: c)
    }

    /// Puts the text and font into the view (only when something changed).
    private func apply(to view: ClickTextView, coordinator c: Coordinator) {
        let key = Key(text: text, heading: heading, secondary: secondary, scale: scale)
        guard c.key != key else { return }
        c.key = key
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        // Body paragraphs regular; original headings semibold. The translation is quieter than the original:
        // a touch smaller, and its headings only medium weight.
        let font = heading ? NSFont.systemFont(ofSize: (secondary ? 16 : 17) * scale, weight: secondary ? .medium : .semibold)
                           : NSFont.systemFont(ofSize: (secondary ? 14 : 15) * scale, weight: .regular)
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .paragraphStyle: style,
        ]))
    }

    /// The real wrapped height at the proposed width. Always re-measured (text, scale and width all arrive here).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ClickTextView, context: Context) -> CGSize? {
        apply(to: view, coordinator: context.coordinator)
        guard let layout = view.layoutManager, let container = view.textContainer else { return nil }
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = max(1, proposed ?? 680)
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    struct Key: Equatable {
        let text: String
        let heading: Bool
        let secondary: Bool
        let scale: Double
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var key: Key?
        var onSelect: ((String) -> Void)?
        private var debounce: Task<Void, Never>?

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            debounce?.cancel()
            // Dragging fires many changes; quote once the selection settles (an empty one never clears the quote).
            debounce = Task { [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let view else { return }
                let range = view.selectedRange()
                guard range.length > 0, NSMaxRange(range) <= view.string.utf16.count else { return }
                let text = (view.string as NSString).substring(with: range)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.onSelect?(text) }
            }
        }
    }
}

/// A ⌘-click means "show me this in the original"; a plain click only selects or deselects. Drops its selection when another
/// view takes focus, so only one paragraph shows a selection at a time.
private final class ClickTextView: NSTextView {
    var onClick: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1 {
            onClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { setSelectedRange(NSRange(location: 0, length: 0)) }
        return ok
    }
}

// MARK: Translation language (Stage 4)

/// Toolbar, next to 原文 | 双语 in bilingual mode: `中文 ▾`. Automatic shows the language it resolved to.
struct TranslationLanguageButton: View {
    let model: BilingualModel
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        @Bindable var bilingual = model
        Menu {
            TranslationLanguageItems(model: model)
        } label: {
            // Primary when usable; greyed out in Original (the default colour would also dim it when enabled).
            Text(model.targetLanguage.nativeName)
                .foregroundStyle(isEnabled ? .primary : .tertiary)
        }
        .menuIndicator(.visible)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .fixedSize()
        .help(L10n.tr("Translate into (\u{21E7}\u{2318}L switches to the last language)"))
        .accessibilityLabel(L10n.tr("Translate into %@", model.targetLanguage.nativeName))
        .popover(isPresented: $bilingual.askingOtherLanguage, arrowEdge: .bottom) {
            OtherLanguageForm { model.chooseLanguage(.fixed($0)) }
        }
    }
}

/// The language list, shared by the toolbar button and View → Translate Into: recent first, then the common ones,
/// then Other….
struct TranslationLanguageItems: View {
    let model: BilingualModel

    var body: some View {
        let choice = model.languageChoice
        let lists = TranslationRecents.menu(recent: TranslationPreferences.shared.recent)
        if !lists.recent.isEmpty {
            Section(L10n.tr("Recent")) {
                ForEach(lists.recent) { item($0, choice: choice) }
            }
        }
        Section {
            Toggle(L10n.tr("Automatic"), isOn: Binding(get: { choice == .automatic }, set: { _ in model.chooseLanguage(.automatic) }))
            ForEach(lists.common) { item($0, choice: choice) }
        }
        Divider()
        Button(L10n.tr("Other\u{2026}")) { model.askingOtherLanguage = true }
    }

    private func item(_ language: TranslationLanguage, choice: TranslationChoice) -> some View {
        Toggle(language.nativeName, isOn: Binding(get: { choice == .fixed(language) },
                                                  set: { _ in model.chooseLanguage(.fixed(language)) }))
    }
}
