import Foundation
import Observation
import ReaderCore

enum MessageState: Equatable {
    case waiting          // sent, no word yet: small spinner
    case streaming
    case done
    case stopped
    case failed(ReaderError)
}

struct ChatMessage: Identifiable, Equatable {
    /// `var` only so a restored chat keeps its ids (quotes selected in an answer point at the answer's id).
    var id = UUID()
    var role: ChatRole
    var text: String
    var kind: RequestKind = .ask
    var quote: QuoteRef?
    var state: MessageState = .done
    /// Waiting, and the model is reasoning: the message says "Thinking…".
    var thinking = false
    /// The model that answers (shown in "Waiting for <model>…").
    var model = ""
    /// When the request left (drives the 2 s "Waiting for…" label).
    var startedAt = Date()
    /// Reasoning text streamed before (or while) answering; never part of the answer or the history.
    var reasoning = ""
    /// When the reasoning began, and how long it took once the answer started or the run ended.
    var thinkStartedAt: Date?
    var thoughtSeconds: Int?
    /// The one-time "this model thinks" line under the thinking row (Translate only).
    var showThinkTip = false
    /// Set once the answer is complete and its quotes are checked against the document.
    var parsed: ParsedAnswer?
    /// Box and ask: the page picture (box drawn on it) and nearest caption, kept so Try Again can resend them.
    var areaImage: ImageAttachment?
    var areaCaption: String?
    /// Box and ask: a permanent line under the area card (e.g. the model can't see images, so the box text was used).
    var areaNote: String?
    /// The reading-partner role the answer was given under; nil for the default role (and Translate, which ignores roles).
    var partnerRole: PartnerRole?

    /// The answer as plain text for the model (quotes without link syntax, no memory block).
    var contextText: String? {
        guard role == .assistant else { return nil }
        let answer = parsed ?? AnswerParser.parse(text, isComplete: true)
        let plain = answer.segments.map { segment -> String in
            switch segment {
            case .text(let t): t
            case .quote(let q, _): "\u{201C}\(q.text)\u{201D}"
            }
        }.joined()
        let trimmed = Self.strippingStrayThinkTags(plain)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Answers saved before the reasoning fix can start or end with a lone `<think>` / `</think>` tag: drop it.
    static func strippingStrayThinkTags(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in ["<think>", "</think>"] {
            while out.hasPrefix(tag) { out = String(out.dropFirst(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            while out.hasSuffix(tag) { out = String(out.dropLast(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return out
    }

    /// What the answer view shows: while streaming the half-written markers are hidden; once checked,
    /// verified quotes are links and the rest plain quoted text.
    var displayMarkdown: String {
        if let parsed { return Self.strippingStrayThinkTags(parsed.markdown()) }
        switch state {
        case .waiting, .streaming: return AnswerParser.streamingMarkdown(text)
        default:
            guard role == .assistant else { return text }
            return Self.strippingStrayThinkTags(AnswerParser.parse(text, isComplete: true).markdown())
        }
    }
}

struct TypeAhead: Equatable {
    let id = UUID()
    let text: String
}

/// One per window (C10): messages, the pending quote and the running stream task.
@Observable
final class ChatSession {
    var messages: [ChatMessage] = [] {
        didSet { if !isStreaming { scheduleSave() } }
    }
    var quote: QuoteRef?
    var draft = ""
    /// Characters typed in the document while a quote exists; the sidebar focuses the composer and consumes them.
    var typeAhead: TypeAhead?
    private(set) var isStreaming = false {
        didSet {
            guard isStreaming != oldValue else { return }
            if isStreaming { UserRequests.shared.begin() } else { UserRequests.shared.end() }
        }
    }
    /// Called right after a request is sent (the window clears the document selection; the quote stays in the chat).
    @ObservationIgnored var onSend: (() -> Void)?
    /// A Box and ask thumbnail was clicked: page (0-based) and box rect in page space. Set by ReaderModel (frozen hook).
    @ObservationIgnored var onRevealArea: ((Int, CGRect) -> Void)?
    /// A question that is not a Box and ask question was sent (the box's faint outline goes away).
    @ObservationIgnored var onQuestionAsked: (() -> Void)?
    /// Shared with the other tabs of the window group (set by the tab's ReaderModel).
    var topic: TopicSession?
    var handle: DocumentHandle?
    /// A short quiet line above the composer (e.g. a quote link whose tab was closed).
    private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?
    /// ⌘K Clear Chat keeps the old messages for a few seconds: the composer shows "Chat cleared · Undo".
    private(set) var canUndoClear = false
    @ObservationIgnored private var clearedMessages: [ChatMessage] = []
    @ObservationIgnored private var undoClearTask: Task<Void, Never>?
    /// Box and ask: draws a boxed area again (thumbnail + picture) for a restored chat, which saves no pictures.
    /// Set by the sidebar.
    @ObservationIgnored var renderArea: ((Int, CGRect) async -> BoxRender?)?

    /// Set by the window once the document is loaded.
    var index: DocumentTextIndex?
    /// Background prep of this document (text, page index, overview). Asking uses whatever is ready.
    @ObservationIgnored var prep: DocumentPrep?
    /// True while prep runs: the sidebar shows a quiet "Preparing document…". Never blocks asking.
    var isPreparing = false
    var currentPage = 0

    private let settings = SettingsStore.shared
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var runID = 0
    private var pending = ""
    private var pendingReasoning = ""
    private var pendingMessageID: UUID?
    /// Retries after running out of room; each one raises the answer length limit (see `ModelRequest.applyLimits`).
    private var retryAttempt = 0

    var canAsk: Bool { settings.isConfigured && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canUseQuote: Bool { settings.isConfigured && quote != nil }
    /// Esc stops a stream, or clears the quote when nothing is streaming (U4).
    var canEscape: Bool { isStreaming || quote != nil }

    // MARK: Quote

    func setQuote(_ new: QuoteRef) {
        quote = new
    }

    func clearQuote() {
        quote = nil
    }

    // MARK: Actions

    func send(_ kind: RequestKind) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        topic?.clearHighlights() // temporary AI highlights end with the next question
        switch kind {
        case .ask: guard !text.isEmpty else { return }
        case .translate, .explain: guard quote != nil else { return }
        }
        onQuestionAsked?()
        stopStreamKeepingText()
        canUndoClear = false
        let label: String
        switch kind {
        case .translate: label = "Translate" // shown through L10n.tr
        case .explain: label = "Explain"
        case .ask: label = text
        }
        let user = ChatMessage(role: .user, text: label, kind: kind, quote: quote)
        dropOldAreaImages()
        messages.append(user)
        quote = nil
        if kind == .ask { draft = "" }
        retryAttempt = 0
        start(after: user.id)
        onSend?()
    }

    /// Box and ask: send a boxed area with the question (or Explain / Translate). `image` is the page region with
    /// the box drawn on it; it only reaches models that can see images.
    func sendArea(_ kind: RequestKind, question: String, quote: QuoteRef, image: ImageAttachment?, caption: String?) {
        topic?.clearHighlights()
        stopStreamKeepingText()
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        var user = ChatMessage(role: .user, text: kind == .ask ? text : (kind == .translate ? "Translate" : "Explain"), kind: kind, quote: quote)
        user.areaImage = image
        user.areaCaption = caption
        dropOldAreaImages()
        messages.append(user)
        retryAttempt = 0
        start(after: user.id)
        onSend?()
    }

    /// "Summarize" on the opening card: a plain question in the chat. The draft and the waiting quote stay as they are.
    func askDocumentSummary() {
        guard settings.isConfigured else { return }
        topic?.clearHighlights()
        onQuestionAsked?()
        stopStreamKeepingText()
        let user = ChatMessage(role: .user, text: L10n.tr("Summarize this document in 3 lines, then list its key terms."), kind: .ask)
        dropOldAreaImages()
        messages.append(user)
        retryAttempt = 0
        start(after: user.id)
    }

    /// Page pictures are big: only the newest message keeps its picture (for Try Again).
    private func dropOldAreaImages() {
        for i in messages.indices where messages[i].areaImage != nil { messages[i].areaImage = nil }
    }

    func stop() {
        guard isStreaming else { return }
        stopStreamKeepingText()
    }

    func escape() {
        if isStreaming { stop() } else { clearQuote() }
    }

    /// The last reply failed or was stopped: Try Again can ask once more.
    var canRetry: Bool {
        guard !isStreaming, let last = messages.last, last.role == .assistant,
              messages.count >= 2, messages[messages.count - 2].role == .user else { return false }
        switch last.state {
        case .failed, .stopped: return true
        default: return false
        }
    }

    func retry() {
        guard canRetry, let last = messages.last else { return }
        let userID = messages[messages.count - 2].id
        if case .failed(let error) = last.state, error == .ranOutWhileThinking {
            retryAttempt += 1
        } else {
            retryAttempt = 0
        }
        messages.removeLast()
        start(after: userID)
    }

    func clear() {
        stopStreamKeepingText()
        topic?.clearHighlights()
        let old = messages
        messages = []
        // Clear Chat also deletes the saved chat (an empty chat removes the file); Undo writes it back.
        saveTask?.cancel()
        if restored { writeNow() } else { clearedBeforeRestore = true }
        guard !old.isEmpty else { return }
        clearedMessages = old
        canUndoClear = true
        undoClearTask?.cancel()
        undoClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self else { return }
            self.canUndoClear = false
            self.clearedMessages = []
        }
    }

    /// "Chat cleared · Undo": puts the cleared messages back (before anything asked since).
    func undoClear() {
        guard canUndoClear else { return }
        undoClearTask?.cancel()
        canUndoClear = false
        let known = Set(messages.map(\.id))
        messages = clearedMessages.filter { !known.contains($0.id) } + messages
        clearedMessages = []
        clearedBeforeRestore = false
        scheduleSave()
    }

    /// Return was pressed but nothing can be sent: say why once, quietly (no beep).
    func explainCannotSend() {
        guard !isStreaming else { return }
        if !settings.isConfigured {
            return // the composer is off and shows its own "Open Settings…" line
        } else if quote != nil {
            showNotice(L10n.tr("Type a question, or use Translate or Explain."))
        }
    }

    /// The tab moved to another topic: old document handles no longer mean anything, so quotes become plain text.
    func clearHighlightsAndLinks() {
        for i in messages.indices {
            guard var parsed = messages[i].parsed else { continue }
            parsed.segments = parsed.segments.map { segment in
                if case .quote(let q, _) = segment { return .quote(q, match: nil) }
                return segment
            }
            messages[i].parsed = parsed
        }
    }

    /// A quote link in message `id` was clicked: jump there (switching tabs if it lives in another one).
    func openQuote(message id: UUID, segment: Int) {
        guard let parsed = messages.first(where: { $0.id == id })?.parsed,
              parsed.segments.indices.contains(segment),
              case .quote(_, let match?) = parsed.segments[segment] else { return }
        if topic?.reveal(match) != true { showNotice(L10n.tr("That document\u{2019}s tab is closed.")) }
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    /// Window closing: cancel everything.
    func shutdown() {
        task?.cancel()
        ticker?.cancel()
        runID += 1
        isStreaming = false
        if saveTask != nil, let documentKey, restored {
            saveTask?.cancel()
            saveTask = nil
            ChatStore.saveNow(savedChat(), key: documentKey)
        }
    }

    // MARK: Saved chat per document (IDEAS.md §4)

    /// The document's content hash (`ReaderModel.documentKey()`); nil until known. Saving starts once the old
    /// chat has been restored, so an early save can never overwrite it.
    private(set) var documentKey: String?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var clearedBeforeRestore = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastWrite: Task<Void, Never>?

    /// Called once the document key is known: puts the saved chat back (before anything asked meanwhile),
    /// then re-checks its quotes against the document. Session memory is not restored (RAM-only, §4c).
    func restoreSavedChat(documentKey key: String) async {
        guard documentKey == nil else { return }
        documentKey = key
        let saved = await ChatStore.load(key: key)
        defer {
            restored = true
            scheduleSave()
        }
        guard let saved, !saved.messages.isEmpty, !clearedBeforeRestore else { return }
        let known = Set(messages.map(\.id))
        let old: [ChatMessage] = saved.messages.filter { !known.contains($0.id) }.map { m in
            var message = ChatMessage(role: m.role, text: m.text, kind: m.kind, quote: m.quote?.quoteRef,
                                      state: m.state == .stopped ? .stopped : .done)
            message.id = m.id
            message.partnerRole = m.partnerRole
            if m.role == .assistant { message.parsed = AnswerParser.parse(m.text, isComplete: true) }
            return message
        }
        guard !old.isEmpty else { return }
        messages = old + messages
        reverifyQuotes(ids: old.filter { $0.role == .assistant }.map(\.id))
    }

    /// Quote links in restored answers: verified again against the open document; the rest stay plain quoted text.
    private func reverifyQuotes(ids: [UUID]) {
        guard let topic, let handle, !ids.isEmpty else { return }
        let sources = topic.textSources()
        let answers = ids.compactMap { id in messages.first { $0.id == id }?.parsed.map { (id, $0) } }
        Task { [weak self] in
            for (id, parsed) in answers {
                let verified = await QuoteVerifier.verify(parsed, current: handle, sources: sources)
                guard let self, let j = self.messages.firstIndex(where: { $0.id == id }) else { continue }
                self.messages[j].parsed = verified
            }
        }
    }

    /// What goes to disk: finished question/answer pairs only.
    private func savedChat() -> SavedChat {
        SavedChatBuilder.build(messages.map { m in
            let finished: SavedChatMessage.State? = switch m.state {
            case .done: .done
            case .stopped: .stopped
            default: nil
            }
            var item = SavedChatBuilder.Item(id: m.id, role: m.role, text: m.text, kind: m.kind, quote: m.quote, finished: finished)
            item.partnerRole = m.partnerRole
            return item
        })
    }

    /// Debounced save (1 s after the last change).
    private func scheduleSave() {
        guard ChatStore.isEnabled, restored, documentKey != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.writeNow()
        }
    }

    /// Writes in order (each write waits for the one before), so a delete never races an older save.
    private func writeNow() {
        guard ChatStore.isEnabled, restored, let key = documentKey else { return }
        let chat = savedChat()
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            await ChatStore.save(chat, key: key)
        }
    }

    // MARK: Streaming

    private func stopStreamKeepingText() {
        guard isStreaming else { return }
        task?.cancel()
        ticker?.cancel()
        runID += 1
        flushPending()
        if let i = messages.lastIndex(where: { $0.role == .assistant }),
           messages[i].state == .waiting || messages[i].state == .streaming {
            messages[i].state = .stopped
            closeThinking(at: i)
        }
        isStreaming = false
        scheduleSave()
    }

    private func flushPending() {
        guard (!pending.isEmpty || !pendingReasoning.isEmpty), let id = pendingMessageID,
              let i = messages.firstIndex(where: { $0.id == id }) else { return }
        if !pendingReasoning.isEmpty {
            if messages[i].thinkStartedAt == nil { messages[i].thinkStartedAt = Date() }
            messages[i].reasoning += pendingReasoning
            pendingReasoning = ""
            ModelTraits.noteThinking(messages[i].model)
            if messages[i].state == .waiting { messages[i].thinking = true }
        }
        if !pending.isEmpty {
            if messages[i].text.isEmpty {
                // The answer starts: the thinking row collapses to "Thought for N s".
                if messages[i].thinkStartedAt != nil { closeThinking(at: i) } else { ModelTraits.noteAnsweredWithoutThinking(messages[i].model) }
            }
            messages[i].text += pending
            messages[i].thinking = false
            if messages[i].state == .waiting { messages[i].state = .streaming }
            pending = ""
        }
        checkThinkTip(at: i)
    }

    private func closeThinking(at i: Int) {
        guard let start = messages[i].thinkStartedAt, messages[i].thoughtSeconds == nil else { return }
        messages[i].thoughtSeconds = max(1, Int(Date().timeIntervalSince(start).rounded()))
        checkThinkTip(at: i)
    }

    /// First time a Translate spends more than 10 s thinking with this model: explain it once.
    private func checkThinkTip(at i: Int) {
        let m = messages[i]
        guard m.kind == .translate, !m.showThinkTip, let start = m.thinkStartedAt,
              !ModelTraits.thinkTipShown(m.model) else { return }
        let seconds = m.thoughtSeconds.map(Double.init) ?? Date().timeIntervalSince(start)
        guard seconds > 10 else { return }
        messages[i].showThinkTip = true
        ModelTraits.markThinkTipShown(m.model)
    }

    private func start(after userID: UUID) {
        guard let userIndex = messages.firstIndex(where: { $0.id == userID }) else { return }
        let user = messages[userIndex]
        let history: [ChatTurn] = messages[..<userIndex].compactMap { m in
            switch m.state {
            case .failed, .waiting: return nil
            default: return m.text.isEmpty ? nil : ChatTurn(role: m.role, text: m.role == .user ? Self.historyText(m) : Self.withoutMemory(m.text))
            }
        }
        var assistant = ChatMessage(role: .assistant, text: "", kind: user.kind, state: .waiting)
        assistant.model = settings.modelLabel
        // Translate ignores roles; the default role gets no tag.
        if user.kind != .translate, settings.role.id != PartnerRole.partner.id { assistant.partnerRole = settings.role }
        messages.append(assistant)
        pendingMessageID = assistant.id
        pending = ""
        pendingReasoning = ""
        isStreaming = true
        runID += 1
        let myRun = runID
        let index = self.index
        let prep = self.prep
        let page = user.quote.flatMap { $0.isFromAnswer ? nil : $0.pageIndex } ?? currentPage

        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.runID == myRun else { return }
                self.flushPending()
            }
        }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let setup = try await self.settings.makeProvider()
                try Task.checkCancellation()
                var input = ContextInput(kind: user.kind, language: self.settings.appLanguage, rules: setup.rules)
                input.question = user.kind == .ask ? user.text : ""
                input.quote = user.quote
                // Translate (sidebar and box bubble) follows this document's language choice (IDEAS §4, U3a).
                if user.kind == .translate {
                    let prefs = TranslationPreferences.shared
                    input.translateTo = prefs.choice(forDocument: prefs.documentKey(of: self))
                }
                input.areaCaption = user.areaCaption
                if let quote = user.quote, quote.isArea {
                    let hasText = !quote.text.isEmpty
                    if setup.supportsImages {
                        var picture = user.areaImage.flatMap { $0.png.isEmpty ? nil : $0 }
                        // A restored chat keeps no pictures: draw the box again for Try Again, else send the text only.
                        if picture == nil, let render = self.renderArea, case .area(let p, let rect, _, _) = quote.source {
                            picture = await render(p, rect)?.image
                            try Task.checkCancellation()
                        }
                        if let picture { input.images = [picture] } else if !hasText { throw ReaderError.areaNotCaptured }
                    } else if hasText {
                        // Stays under the area card for good (not a 3 s notice).
                        if let i = self.messages.firstIndex(where: { $0.id == userID }) {
                            self.messages[i].areaNote = L10n.tr("This model can't see images, so the text inside the box was used.")
                        }
                    } else {
                        throw ReaderError.areaNeedsVision
                    }
                }
                input.history = history
                // Reading partner (Stage 6): role + profile in the stable system part; Translate ignores them.
                input.role = self.settings.role
                input.profile = self.settings.profile
                input.currentDocument = self.handle.flatMap { self.topic?.document($0) }
                input.sessionDocuments = self.topic?.openDocuments ?? []
                input.memory = self.topic?.memory.notes ?? []
                let local = self.settings.provider.isLocal || LaunchOptions.isDemo
                input.isLocal = local
                // Translate on a local model sends only the passage: no page context, no prep.
                if let index, !(user.kind == .translate && local) {
                    let p = await index.contextPieces(pageIndex: page, quote: user.quote?.text ?? "")
                    input.title = p.title
                    input.headings = p.headings
                    input.nearestHeading = p.nearest
                    input.before = p.before
                    input.after = p.after
                    input.pageNumber = page + 1
                }
                if case .answer(let id)? = user.quote?.source {
                    input.answerContext = self.messages.first { $0.id == id }?.contextText
                }
                if user.kind != .translate { input.prepared = await prep?.snapshot() }
                // Searching pages and joining the whole text happen off the main thread (C7).
                let budget = setup.budget
                let built = await Task.detached { ContextBuilder(budget: budget).build(input) }.value
                try Task.checkCancellation()
                var request = built.request
                request.applyLimits(isLocal: self.settings.provider.isLocal || LaunchOptions.isDemo,
                                    thinks: ModelTraits.thinks(self.settings.modelLabel), attempt: self.retryAttempt)
                for try await event in setup.provider.stream(request) {
                    guard self.runID == myRun else { return }
                    switch event {
                    case .text(let chunk): self.pending += chunk
                    case .thinking(let chunk): self.pendingReasoning += chunk
                    }
                }
                guard self.runID == myRun else { return }
                self.finish(run: myRun, error: nil)
            } catch is CancellationError {
                return
            } catch {
                guard self.runID == myRun else { return }
                self.finish(run: myRun, error: error as? ReaderError ?? .other(error.localizedDescription))
            }
        }
    }

    private func finish(run: Int, error: ReaderError?) {
        guard runID == run else { return }
        ticker?.cancel()
        flushPending()
        if let i = messages.lastIndex(where: { $0.role == .assistant }) {
            closeThinking(at: i)
            if let error {
                messages[i].state = .failed(error)
            } else if messages[i].text.isEmpty {
                messages[i].state = .failed(.emptyAnswer)
            } else {
                messages[i].state = .done
                finalize(messageID: messages[i].id)
            }
        }
        isStreaming = false
        scheduleSave()
    }

    /// Parse the finished answer, check its quotes against the real text, then record memory and mark the passages.
    private func finalize(messageID: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let parsed = AnswerParser.parse(messages[i].text, isComplete: true)
        messages[i].parsed = parsed
        guard let topic, let handle else { return }
        let sources = topic.textSources()
        Task { [weak self] in
            let verified = await QuoteVerifier.verify(parsed, current: handle, sources: sources)
            guard let self, let j = self.messages.firstIndex(where: { $0.id == messageID }) else { return }
            self.messages[j].parsed = verified
            let notes = verified.memory.map { note -> MemoryNote in
                var n = note
                let doc = n.document ?? handle
                n.document = doc
                n.documentName = topic.document(doc)?.name
                return n
            }
            topic.memory.add(notes)
            // Only the newest answer is marked; a newer question has already cleared the old marks.
            guard self.messages.last?.id == messageID, !self.isStreaming else { return }
            let tip = Self.tip(for: verified)
            topic.showHighlights(verified.verifiedMatches.map { AIHighlight(match: $0, tip: tip) })
        }
    }

    /// The start of the answer, as the tooltip of its highlights.
    private static func tip(for answer: ParsedAnswer) -> String {
        var plain = ""
        for case .text(let t) in answer.segments {
            plain = t.replacingOccurrences(of: "[*#_`>]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty { break }
        }
        let line = plain.split(whereSeparator: \.isNewline).first.map(String.init) ?? plain
        return line.count > 120 ? String(line.prefix(120)) + "\u{2026}" : line
    }

    private static func withoutMemory(_ raw: String) -> String {
        guard let r = raw.range(of: AnswerMarkup.memoryOpen) else { return raw }
        return String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How an earlier user turn is shown to the model: the quote (short) plus what was asked.
    private static func historyText(_ m: ChatMessage) -> String {
        guard let q = m.quote else { return m.text }
        if q.isArea {
            let inside = q.text.isEmpty ? "" : ": " + (q.text.count > 400 ? String(q.text.prefix(400)) + "…" : q.text)
            return "Area boxed on page \(q.pageIndex + 1)\(inside)\n\n\(m.kind == .ask ? m.text : Prompts.defaultQuestion(for: m.kind, area: true))"
        }
        let short = q.text.count > 400 ? String(q.text.prefix(400)) + "…" : q.text
        let label = q.isFromAnswer ? "Passage (from an earlier answer)" : "Passage"
        return "\(label): \(short)\n\n\(m.kind == .ask ? m.text : Prompts.defaultQuestion(for: m.kind))"
    }
}

/// User requests in flight across all windows. Background prep on a local model waits for them and steps aside
/// when one starts (the model answers one request at a time).
final class UserRequests {
    static let shared = UserRequests()
    private(set) var active = 0
    private var onBusy: [UUID: () -> Void] = [:]

    var isIdle: Bool { active == 0 }

    func begin() {
        active += 1
        guard active == 1 else { return }
        for handler in onBusy.values { handler() }
    }

    func end() {
        active = max(0, active - 1)
    }

    /// Calls `handler` each time the first request starts, until `removeObserver`.
    func observeBusy(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        onBusy[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        onBusy[id] = nil
    }

    /// Returns once no request has run for `quiet` (a follow-up often comes right after an answer).
    func waitUntilIdle(quiet: Duration = .seconds(2)) async {
        while !Task.isCancelled {
            if isIdle {
                try? await Task.sleep(for: quiet)
                if isIdle || Task.isCancelled { return }
            } else {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
