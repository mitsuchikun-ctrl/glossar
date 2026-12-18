import AppKit
import ReaderCore
import SwiftUI

struct SidebarView: View {
    let model: ReaderModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var composerFocused: Bool
    @State private var distanceFromBottom: CGFloat = 0
    @State private var returnKey = ReturnKeyMonitor()
    /// Streaming follows the text at most this often (the transcript doesn't jump on every 50 ms flush).
    @State private var lastFollow = Date.distantPast

    private var session: ChatSession { model.session }
    private var settings: SettingsStore { SettingsStore.shared }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                // D19: one quiet row: role, then the Notes toggle.
                HStack(spacing: 8) {
                    RolePicker(model: model)
                    Spacer(minLength: 0)
                    NotesToggle(model: model)
                }
                .padding(.horizontal, 16) // one 16 pt gutter for all sidebar content
                .padding(.vertical, 6)
                if model.showsNotes {
                    NotesPanel(model: model)
                } else {
                    transcript
                }
                if showsPrepStatus { prepStatus }
                if !model.showsNotes, model.loadState == .ready, model.isReadingScan || !model.hasTextLayer { scannedNotice }
                if !model.showsNotes {
                    SessionMemoryView(model: model, maxNotesHeight: min(168, geo.size.height * 0.35))
                }
                // The memory panel draws its own top rule; no second line while it is shown.
                if model.showsNotes || model.topic.memory.notes.isEmpty { Divider() }
                composer
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: showsPrepStatus)
        }
        .onChange(of: composerFocused) { _, focused in returnKey.isActive = focused }
        // Asking (or quoting) while Notes is open: back to the chat, so the answer is seen.
        .onChange(of: session.messages.count) { old, new in if new > old { model.showsNotes = false } }
        .onChange(of: session.quote) { _, new in if new != nil { model.showsNotes = false } }
        .environment(\.answerTypeAhead, { session.typeAhead = TypeAhead(text: $0) })
        .environment(\.readerModel, model)
        .onAppear {
            returnKey.start(window: { model.window }, send: { sendFromReturn() })
            installAreaRenderer()
        }
        .onDisappear { returnKey.stop() }
        .onChange(of: model.focusComposerToken) { _, _ in composerFocused = true; takeTypeAhead() }
        .onAppear {
            // Opening the sidebar with a quote waiting: typing goes straight into the input (U5).
            if session.quote != nil { DispatchQueue.main.async { composerFocused = true } }
            // The key that opened the sidebar (typing on the page with it closed) is still waiting.
            takeTypeAhead()
        }
        .onChange(of: session.typeAhead) { _, _ in takeTypeAhead() }
    }

    /// Typing on the page with a quote waiting goes straight into the Ask box (U2); the page keeps focus until then, so
    /// ⌘C still copies the selection. The first printable key arrives here (ReaderWindow opens a closed sidebar first).
    private func takeTypeAhead() {
        guard model.sidebarOpen, let new = session.typeAhead else { return }
        session.typeAhead = nil
        composerFocused = true
        // Insert through the field editor once it has focus: writing to `draft` first gets
        // overwritten by the editor's stale text, and focusing selects all, so the first
        // character was lost. Put the caret at the end, then type into the editor.
        let text = new.text
        DispatchQueue.main.async {
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                editor.insertText(text, replacementRange: editor.selectedRange())
            } else {
                session.draft += text
            }
        }
    }

    /// Return in the composer: send, or say quietly why nothing was sent.
    private func sendFromReturn() {
        if session.canAsk { session.send(.ask) } else { session.explainCannotSend() }
    }

    /// A restored chat keeps no Box and ask pictures: they are drawn again on demand (thumbnail, Try Again)
    /// from a private copy of the document, created on first use.
    private func installAreaRenderer() {
        guard session.renderArea == nil else { return }
        let data = model.bilingual.fileData
        let url = model.pdf?.documentURL
        var renderer: BoxRenderer?
        session.renderArea = { page, rect in
            let r = renderer ?? BoxRenderer(data: data, url: url, password: nil)
            renderer = r
            return await r.render(pageIndex: page, rect: rect)
        }
    }

    /// A scanned PDF: one quiet line, whether or not the chat is empty or a model is chosen (U19: no subtitle). While the
    /// words are being recognised it says so; if nothing could be read, it says there is no text.
    private var scannedNotice: some View {
        Text(model.isReadingScan ? L10n.tr("Reading the scanned pages\u{2026}") : L10n.tr("This PDF has no text to select."))
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }

    /// Only while the user's ask is actually waiting (no word yet) and the document is still being prepared.
    private var showsPrepStatus: Bool {
        guard session.isPreparing, let last = session.messages.last, last.role == .assistant else { return false }
        return last.state == .waiting
    }

    /// Quiet one-liner while the user's ask waits on document prep; it fades away when done.
    private var prepStatus: some View {
        Text(L10n.tr("Preparing document\u{2026}"))
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .transition(.opacity)
            .accessibilityLabel(L10n.tr("Preparing document\u{2026}"))
    }

    // MARK: Transcript

    /// Within this distance of the end counts as "at the bottom": streaming keeps following; scrolled further up, it doesn't.
    private static let bottomSlack: CGFloat = 120

    @ViewBuilder
    private var transcript: some View {
        if session.messages.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) { // 24 between turns
                        let lastID = session.messages.last?.id
                        let newestQuoteID = session.messages.last { $0.role == .user && $0.quote != nil }?.id
                        let canRetryLast = session.canRetry
                        ForEach(turns, id: \.first!.id) { turn in
                            VStack(alignment: .leading, spacing: 8) { // 8 inside a turn
                                ForEach(turn) { message in
                                    // Equatable: only the streaming message re-renders per token.
                                    MessageView(message: message, isLast: message.id == lastID,
                                                isNewestQuote: message.id == newestQuoteID,
                                                canRetry: message.id == lastID && canRetryLast,
                                                retry: { session.retry() }, openSettings: { openSettings() },
                                                openQuote: { session.openQuote(message: message.id, segment: $0) },
                                                selectQuote: { session.setQuote(QuoteRef(selection: $0, answer: message.id)) },
                                                revealArea: { session.onRevealArea?($0, $1) })
                                        .equatable()
                                        .id(message.id)
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    // The turns are exactly as wide as the sidebar, whatever a picture inside an answer wants.
                    .containerRelativeFrame(.horizontal) { length, _ in max(0, length - 32) }
                    .padding(16)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentSize.height - (geo.contentOffset.y + geo.containerSize.height)
                } action: { _, new in
                    distanceFromBottom = new
                }
                // A new message is the user's own send (or its reply): always follow it.
                .onChange(of: session.messages.count) { _, _ in scrollToBottom(proxy) } // Return-to-send: instant
                // Streaming text follows only while the user is at the bottom, at most every 150 ms.
                .onChange(of: session.messages.last?.text) { _, _ in
                    guard distanceFromBottom < Self.bottomSlack, Date().timeIntervalSince(lastFollow) > 0.15 else { return }
                    lastFollow = Date()
                    scrollToBottom(proxy)
                }
                // The end of a reply (and its Save / Share row) is always reached if the user was following.
                .onChange(of: session.isStreaming) { _, streaming in
                    if !streaming, distanceFromBottom < Self.bottomSlack { scrollToBottom(proxy) }
                }
            }
        }
    }

    /// Messages grouped into turns: a question and its reply.
    private var turns: [[ChatMessage]] {
        var out: [[ChatMessage]] = []
        for m in session.messages {
            if m.role == .assistant, !out.isEmpty, out[out.count - 1].last?.role == .user {
                out[out.count - 1].append(m)
            } else {
                out.append([m])
            }
        }
        return out
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Spacer()
            if !settings.isConfigured {
                FoundOnThisMacCard()
            } else if model.hasTextLayer, session.quote == nil {
                // Hidden while a quote waits: it would be the wrong message, and it would jump up as the composer grows.
                VStack(spacing: 16) { // D8: comfortable gap between the line and the link
                    Text(L10n.tr("Select text to ask about it")).foregroundStyle(.secondary)
                    SummarizeLink(model: model) // U11: a quiet link, never a card
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    // MARK: Composer

    private var composer: some View {
        @Bindable var session = session
        return VStack(alignment: .leading, spacing: 8) {
            Group {
                if session.canUndoClear {
                    // ⌘K: a short way back instead of a confirmation dialog.
                    ActionBlock(message: L10n.tr("Chat cleared")) {
                        Button(L10n.tr("Undo")) { session.undoClear() }.quietAction()
                    }
                    .transition(.opacity)
                } else if let notice = session.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            .animation(quoteAnimation, value: session.canUndoClear)
            Group {
                if let quote = session.quote {
                    QuoteCard(quote: quote, lines: 3, showMeta: true, onRemove: { withAnimation(quoteAnimation) { session.clearQuote() } })
                        .transition(.opacity) // D12/U3: opacity only, nil under Reduce Motion
                        .helperAnchor(.quoteCard) //
                }
            }
            .animation(quoteAnimation, value: session.quote)
            if !settings.isConfigured {
                // No model: the composer is off and one quiet line says what to do.
                // One coloured button (D23) so the block fits 280 pt; the guided set-up sits under it as a small grey button.
                VStack(alignment: .leading, spacing: 6) {
                    ActionBlock(message: L10n.tr("Choose a model in Settings first")) {
                        Button(L10n.tr("Open Settings\u{2026}")) { openSettings() }
                            .buttonStyle(.primaryAction).controlSize(.small)
                    }
                    SetUpAILink()
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                TextField(L10n.tr("Ask about this\u{2026}"), text: $session.draft, axis: .vertical)
                    .disabled(!settings.isConfigured)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    // Return is handled in the field editor (ReturnKeyMonitor); this is the fallback.
                    .onSubmit { sendFromReturn() }
                    .onKeyPress(keys: [.escape], phases: .down) { _ in
                        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                        guard session.canEscape else { return .ignored }
                        session.escape()
                        return .handled
                    }
                    .accessibilityLabel(L10n.tr("Ask a question"))
                sendOrStop
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            .helperAnchor(.askField) //
            Group {
                if session.quote != nil {
                    HStack(spacing: 16) {
                    Button { session.send(.translate) } label: {
                        Label(L10n.tr("Translate"), systemImage: "translate")
                    }
                    .quietAction()
                    .disabled(!session.canUseQuote)
                    .help(L10n.tr("Translate \u{2303}\u{2318}T"))
                    Button { session.send(.explain) } label: {
                        Label(L10n.tr("Explain"), systemImage: "lightbulb")
                    }
                    .quietAction()
                    .disabled(!session.canUseQuote)
                    .help(L10n.tr("Explain \u{2303}\u{2318}E"))
                    Spacer()
                    }
                    .helperAnchor(.translateExplain)
                    // U3: opacity only.
                    .transition(.opacity)
                }
            }
            .animation(quoteAnimation, value: session.quote != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var quoteAnimation: Animation? { reduceMotion ? nil : Motion.quick }

    private var sendOrStop: some View {
        Button {
            if session.isStreaming { session.stop() } else { session.send(.ask) }
        } label: {
            Image(systemName: session.isStreaming ? "stop.circle.fill" : "arrow.up.circle.fill")
                .font(.title2)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .foregroundStyle(session.isStreaming || session.canAsk ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
        .disabled(!session.isStreaming && !session.canAsk)
        .help(session.isStreaming ? L10n.tr("Stop (\u{2318}.)") : L10n.tr("Send (Return)"))
        .accessibilityLabel(session.isStreaming ? L10n.tr("Stop") : L10n.tr("Send"))
    }
}

struct MessageView: View {
    let message: ChatMessage
    let isLast: Bool
    /// The newest quote in the chat: the guide points at it.
    var isNewestQuote = false
    /// The last reply failed or was stopped (Try Again works only there).
    var canRetry = false
    let retry: () -> Void
    let openSettings: () -> Void
    let openQuote: (Int) -> Void
    /// Words selected in a finished answer: they become the quote in the input.
    let selectQuote: (String) -> Void
    /// Clicking a Box and ask thumbnail: page (0-based) and rect.
    var revealArea: ((Int, CGRect) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch message.role {
            case .user:
                if let quote = message.quote {
                    if isNewestQuote {
                        QuoteCard(quote: quote, lines: 1, onReveal: revealArea).helperAnchor(.chatQuote)
                    } else {
                        QuoteCard(quote: quote, lines: 1, onReveal: revealArea)
                    }
                }
                if let note = message.areaNote {
                    Text(note).font(.caption).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let icon = message.kind.iconName {
                        Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(message.kind == .ask ? message.text : L10n.tr(message.text)).fontWeight(.semibold)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .assistant:
                assistant
            }
        }
    }

    private var answer: some View {
        // A finished answer is selectable text that quotes into the input; while it streams it stays plain SwiftUI.
        MarkdownView(text: message.displayMarkdown, onQuote: openQuote,
                     onSelect: message.state != .streaming ? selectQuote : nil)
    }

    @ViewBuilder
    private var assistant: some View {
        if let role = message.partnerRole {
            // Answers under a non-default role carry its name, quietly.
            Text(RolePicker.displayName(role)).font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel(L10n.tr("Reading partner role: %@", RolePicker.displayName(role)))
        }
        if message.state == .waiting {
            WaitingRow(message: message)
        } else if !message.reasoning.isEmpty {
            ThoughtRow(message: message)
        }
        if message.showThinkTip { ThinkTip(openSettings: openSettings) }
        switch message.state {
        case .waiting:
            EmptyView()
        case .failed(let error):
            if !message.text.isEmpty { answer }
            ActionBlock(message: error.localizedMessage, systemImage: "exclamationmark.circle") {
                if canRetry { Button(L10n.tr("Try Again"), action: retry).quietAction() }
                if error.suggestsSettings { Button(L10n.tr("Open Settings\u{2026}"), action: openSettings).quietAction() }
            }
        case .stopped:
            if !message.text.isEmpty { answer }
            if canRetry {
                ActionBlock(message: L10n.tr("Stopped")) {
                    Button(L10n.tr("Try Again"), action: retry).quietAction()
                }
            } else {
                Text(L10n.tr("Stopped")).font(.caption).foregroundStyle(.secondary)
            }
        case .streaming:
            answer
        case .done:
            answer
            // the pin and Share under a finished answer.
            HStack(spacing: 4) {
                PinButton(message: message, isNewest: isLast)
                ShareAnswerButton(message: message)
            }
            .buttonStyle(.quietIcon)
            // The hit area's padding would push the first label off the gutter: pull it back to the text edge.
            .padding(.leading, -4)
        }
    }
}

/// Closures only capture the session and message ids, so they never decide equality: an unchanged message
/// is not re-rendered while another one streams.
extension MessageView: Equatable {
    static func == (a: MessageView, b: MessageView) -> Bool {
        a.message == b.message && a.isLast == b.isLast && a.isNewestQuote == b.isNewestQuote && a.canRetry == b.canRetry
    }
}

private extension RequestKind {
    /// The small icon in a history heading; free questions keep a plain heading.
    var iconName: String? {
        switch self {
        case .translate: "translate"
        case .explain: "lightbulb"
        case .ask: nil
        }
    }
}

extension EnvironmentValues {
    /// The window's model, for views deep in the sidebar ( Save / Share under answers).
    @Entry var readerModel: ReaderModel? = nil
}
