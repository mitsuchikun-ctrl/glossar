import CoreGraphics
import Foundation

public enum TrimStep: String, Sendable, Equatable {
    case oldTurns, headings, memory, pages, overview, surrounding, answer, quote
}

public struct ContextInput: Sendable {
    public var title: String?
    public var headings: [String]
    public var nearestHeading: String?
    public var pageNumber: Int?
    /// Text just before / after the quote, from `ContextBuilder.surroundingParts`.
    public var before: String
    public var after: String
    public var quote: QuoteRef?
    public var kind: RequestKind
    /// What the user typed. Empty for Translate / Explain.
    public var question: String
    public var history: [ChatTurn]
    /// App language: answers use it; Translate goes into it (or the other way if the quote is already in it).
    public var language: AppLanguage
    public var rules: AnswerRuleStyle
    /// Translate target (Stage 4): the document's choice; `.automatic` keeps the old behaviour.
    public var translateTo: TranslationChoice = .automatic
    /// Local model (LM Studio / Ollama): Translate then sends only the passage, to keep it fast.
    public var isLocal = false
    /// The asking tab's document, and every document of the topic session (for `[[Dn p.N: …]]` quotes).
    public var currentDocument: SessionDocument?
    public var sessionDocuments: [SessionDocument]
    /// The session memory; the builder picks what fits the budget.
    public var memory: [MemoryNote]
    /// What background prep has ready for the asking document (nil until its text is extracted). Small files go
    /// out whole as `ModelRequest.documentBlock`; large ones get the overview and the most relevant pages.
    public var prepared: PreparedDocument?
    /// The whole answer a quote was selected in. Used (instead of the PDF text around the quote) when the
    /// quote's source is `.answer`.
    public var answerContext: String?
    /// Box and ask (Stage 3): pictures passed through to `ModelRequest.images` unchanged.
    public var images: [ImageAttachment] = []
    /// Box and ask: the caption or heading nearest the box (e.g. "Figure 3: NEV retail by month"), if found.
    public var areaCaption: String?
    /// Stage 6 reading partner: the chosen role and the user's profile. Both go into the stable system prompt
    /// right after the rules; Translate ignores them (it stays lean for local models).
    public var role: PartnerRole = .partner
    public var profile: ReaderProfile = ReaderProfile()

    // Signature frozen (specs/stage2-interfaces.md §6). Worker B may add parameters with defaults only.
    public init(title: String? = nil, headings: [String] = [], nearestHeading: String? = nil, pageNumber: Int? = nil,
                before: String = "", after: String = "", quote: QuoteRef? = nil, kind: RequestKind,
                question: String = "", history: [ChatTurn] = [],
                language: AppLanguage = .english, rules: AnswerRuleStyle = .full,
                currentDocument: SessionDocument? = nil, sessionDocuments: [SessionDocument] = [],
                memory: [MemoryNote] = []) {
        self.title = title
        self.headings = headings
        self.nearestHeading = nearestHeading
        self.pageNumber = pageNumber
        self.before = before
        self.after = after
        self.quote = quote
        self.kind = kind
        self.question = question
        self.history = history
        self.language = language
        self.rules = rules
        self.currentDocument = currentDocument
        self.sessionDocuments = sessionDocuments
        self.memory = memory
    }
}

public struct BuiltContext: Sendable, Equatable {
    public var request: ModelRequest
    public var trimmed: [TrimStep]
    /// Characters in the final request (system + every turn).
    public var characterCount: Int
    public var quoteWasCut: Bool
}

/// The one place that decides what the model sees (C11). Budget is in characters.
public struct ContextBuilder: Sendable {
    public static let claudeBudget = 32_000
    public static let localBudget = 10_000
    public static let headingsCap = 1_500
    public static let surroundingRadius = 1_500
    public static let maxHistoryTurns = 6

    public var budget: Int

    public init(budget: Int) {
        self.budget = budget
    }

    // MARK: Pieces

    /// Outline headings as "- title" lines, at most `cap` characters, cut at a line boundary.
    public static func headingsList(_ headings: [String], cap: Int = headingsCap) -> [String] {
        var out: [String] = []
        var used = 0
        for h in headings {
            let line = h.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if used + line.count + 3 > cap { break }
            out.append(line)
            used += line.count + 3
        }
        return out
    }

    /// Text ±`radius` characters around the quote. Near a page edge it reaches into the neighbouring page.
    public static func surroundingParts(pageText: (Int) -> String?, pageIndex: Int, quote: String,
                                        radius: Int = surroundingRadius) -> (before: String, after: String) {
        guard let page = pageText(pageIndex), !page.isEmpty else { return ("", "") }
        let ns = page as NSString
        // Whitespace, ligature and punctuation tolerant; a quote that runs over a page break still anchors at its start.
        var found = TextMatcher.rangeAllowingPartial(of: quote, in: page) ?? NSRange(location: 0, length: 0)
        found.length = min(found.length, ns.length - found.location)

        var before = ns.substring(with: NSRange(location: max(0, found.location - radius),
                                                length: found.location - max(0, found.location - radius)))
        let afterStart = found.location + found.length
        var after = ns.substring(with: NSRange(location: afterStart, length: min(radius, ns.length - afterStart)))

        if found.location < radius, pageIndex > 0, let prev = pageText(pageIndex - 1) {
            before = String(prev.suffix(radius - found.location)) + "\n" + before
        }
        if ns.length - afterStart < radius, let next = pageText(pageIndex + 1) {
            after += "\n" + String(next.prefix(radius - (ns.length - afterStart)))
        }
        return (before, after)
    }

    // MARK: Build

    /// Layout (owner decision 2026-12-10, for local prefix caching): the system prompt holds what stays the same for
    /// every question on this document (rules, title, documents, outline, overview), in a fixed order. The user
    /// message ends with what changes (notes, matching pages, page, section, surroundings, passage, question).
    /// Translate never sends the prepared document; on local models it sends only the passage (no context, notes or
    /// history). Online models keep the nearby text and history for ambiguous terms.
    public func build(_ input: ContextInput) -> BuiltContext {
        let target = input.translateTo.resolve(for: input.quote?.text ?? "", app: input.language)
        let rules = Prompts.system(kind: input.kind, language: input.language, translateTo: target, rules: input.rules)
        let bare = input.kind == .translate && input.isLocal

        // Prepared document (never for Translate, which only needs the passage).
        var documentBlock: String?
        var overview: String?
        var pagesRanked: [SelectedPage] = []
        if input.kind != .translate, let prepared = input.prepared, prepared.characterCount > 0 {
            if prepared.fitsWhole(title: input.title, budget: budget) {
                documentBlock = prepared.wholeDocumentBlock(title: input.title)
            } else {
                overview = prepared.overview
                let here = (input.quote.flatMap { $0.isFromAnswer ? nil : $0.pageIndex }) ?? ((input.pageNumber ?? 1) - 1)
                pagesRanked = PageSelector.ranked(prepared: prepared, query: input.question + "\n" + (input.quote?.text ?? ""),
                                                  excluding: [here], budget: budget * 35 / 100)
            }
        }
        let whole = documentBlock != nil

        var history = bare ? [] : Self.normalized(Array(input.history.suffix(Self.maxHistoryTurns)))
        // With the whole text in the system prompt, headings and the text around the quote would only repeat it.
        var headings = (whole || bare) ? [] : Self.headingsList(input.headings)
        let documents = (input.sessionDocuments.count > 1 && !bare) ? input.sessionDocuments : []
        let memoryPlan = bare ? [] : Self.memoryLines(input.memory, current: input.currentDocument, documents: input.sessionDocuments,
                                                      cap: max(500, budget / 4))
        var memoryKept = Array(memoryPlan.indices) // priority order; the tail goes first when trimming
        // A quote from an answer brings that whole answer instead of the PDF text around it.
        let fromAnswer = input.quote?.isFromAnswer ?? false
        var answer = (fromAnswer && !bare) ? input.answerContext.flatMap { $0.isEmpty ? nil : $0 } : nil
        var before = (whole || fromAnswer || bare) ? "" : input.before
        var after = (whole || fromAnswer || bare) ? "" : input.after
        var quote = input.quote?.text
        let question = input.question.isEmpty ? Prompts.defaultQuestion(for: input.kind, area: input.quote?.isArea ?? false) : input.question
        var trimmed: [TrimStep] = []
        var quoteCut = input.quote?.wasCut ?? false

        let areaLine: String? = input.quote.flatMap { q in
            q.isArea ? Self.areaLine(page: q.pageIndex + 1, caption: input.areaCaption, hasImage: !input.images.isEmpty,
                                     hasText: !q.text.isEmpty) : nil
        }
        let partner = Self.partnerLines(kind: input.kind, role: input.role, profile: input.profile)
        func system() -> String {
            Self.systemPrompt(rules: rules, partner: partner, title: (whole || bare) ? nil : input.title, documents: documents,
                              current: input.currentDocument?.handle, headings: headings, overview: overview)
        }
        func compose() -> String {
            Self.userMessage(nearest: (fromAnswer || bare) ? nil : input.nearestHeading,
                             page: (fromAnswer || bare) ? nil : input.pageNumber, before: before, after: after, quote: quote,
                             question: question, answer: answer,
                             memory: memoryKept.map { memoryPlan[$0] }.sorted { $0.order < $1.order }.map(\.line),
                             pages: pagesRanked.sorted { $0.page < $1.page }, area: areaLine)
        }
        func total() -> Int {
            system().count + (documentBlock?.count ?? 0) + history.reduce(0) { $0 + $1.text.count } + compose().count
        }

        var over = total() - budget
        if over > 0, !history.isEmpty {
            while over > 0, !history.isEmpty {
                history.removeFirst()
                while let first = history.first, first.role == .assistant { history.removeFirst() }
                over = total() - budget
            }
            trimmed.append(.oldTurns)
        }
        if over > 0, !headings.isEmpty {
            headings = []
            trimmed.append(.headings)
            over = total() - budget
        }
        if over > 0, !memoryKept.isEmpty {
            // Least important notes first; the quote and question are never touched by memory.
            while over > 0, !memoryKept.isEmpty {
                memoryKept.removeLast()
                over = total() - budget
            }
            trimmed.append(.memory)
        }
        if over > 0, !pagesRanked.isEmpty {
            // Least relevant pages first.
            while over > 0, !pagesRanked.isEmpty {
                pagesRanked.removeLast()
                over = total() - budget
            }
            trimmed.append(.pages)
        }
        if over > 0, overview != nil {
            overview = nil
            trimmed.append(.overview)
            over = total() - budget
        }
        if over > 0, !(before.isEmpty && after.isEmpty) {
            // Shave the far ends; the text next to the quote survives longest. Take from the longer side
            // first, so a short side is never emptied while the other still has room.
            let (b, a) = Self.shaved(before: before, after: after, by: over)
            before = b
            after = a
            trimmed.append(.surrounding)
            over = total() - budget
        }
        if over > 0, let a = answer {
            // The answer around the quote is context only: shave its tail before touching the quote.
            answer = String(a.prefix(max(0, a.count - over)))
            if answer?.isEmpty == true { answer = nil }
            trimmed.append(.answer)
            over = total() - budget
        }
        if over > 0, let q = quote, !q.isEmpty {
            quote = String(q.prefix(max(0, q.count - over)))
            quoteCut = true
            trimmed.append(.quote)
        }

        var turns = history
        turns.append(ChatTurn(role: .user, text: compose()))
        let request = ModelRequest(system: system(), turns: turns, kind: input.kind,
                                   question: input.question, quote: quote, documentBlock: documentBlock,
                                   images: input.images)
        return BuiltContext(request: request, trimmed: trimmed, characterCount: total(), quoteWasCut: quoteCut)
    }

    /// Drops leading assistant turns and merges neighbours with the same role, so providers always
    /// see user, assistant, user, ...
    static func normalized(_ turns: [ChatTurn]) -> [ChatTurn] {
        var out: [ChatTurn] = []
        for t in turns where !t.text.isEmpty {
            if let last = out.last, last.role == t.role {
                out[out.count - 1].text += "\n\n" + t.text
            } else {
                out.append(t)
            }
        }
        while let first = out.first, first.role == .assistant { out.removeFirst() }
        if let last = out.last, last.role == .user { out.removeLast() } // the new user turn follows
        return out
    }

    /// Drops `amount` characters in total from the far ends of `before` and `after`, evenly while both
    /// have room, otherwise all from the side that still has some.
    static func shaved(before: String, after: String, by amount: Int) -> (String, String) {
        let keep = max(0, before.count + after.count - amount)
        var keepBefore = keep / 2
        var keepAfter = keep - keepBefore
        if before.count < keepBefore {
            keepBefore = before.count
            keepAfter = keep - keepBefore
        } else if after.count < keepAfter {
            keepAfter = after.count
            keepBefore = keep - keepAfter
        }
        return (String(before.suffix(keepBefore)), String(after.prefix(keepAfter)))
    }

    /// Memory notes as prompt lines, most useful first: notes from the asking document, then the others,
    /// each newest first, as many as fit `cap` characters. Dropping from the tail keeps the best ones.
    static func memoryLines(_ notes: [MemoryNote], current: SessionDocument?, documents: [SessionDocument],
                            cap: Int) -> [(order: Int, line: String)] {
        func isCurrent(_ n: MemoryNote) -> Bool {
            if let d = n.document { return d == current?.handle }
            return n.documentName == nil || n.documentName == current?.name
        }
        func line(_ n: MemoryNote) -> String {
            var tag = ""
            let page = n.page.map { "p.\($0)" }
            if isCurrent(n) {
                tag = page ?? ""
            } else {
                let source = n.document.flatMap { d in documents.contains { $0.handle == d } ? "\(d)" : nil } ?? n.documentName
                tag = [source, page].compactMap { $0 }.joined(separator: " ")
            }
            let text = n.text.count > 200 ? String(n.text.prefix(199)) + "…" : n.text
            return tag.isEmpty ? "- \(text)" : "- [\(tag)] \(text)"
        }
        let newestFirst = Array(notes.reversed())
        let ordered = newestFirst.filter(isCurrent) + newestFirst.filter { !isCurrent($0) }
        var out: [(Int, String)] = []
        var used = 0
        for n in ordered {
            let l = line(n)
            if used + l.count + 1 > cap { break }
            used += l.count + 1
            out.append((notes.firstIndex(of: n) ?? 0, l))
        }
        // Priority order; the caller shows the kept ones in the order the notes were made (`order`).
        return out.map { (order: $0.0, line: $0.1) }
    }

    /// Role paragraph and profile line (Stage 6). None for Translate; the default role adds nothing.
    public static func partnerLines(kind: RequestKind, role: PartnerRole, profile: ReaderProfile) -> [String] {
        guard kind != .translate else { return [] }
        return [role.promptParagraph, profile.promptLine].compactMap { $0 }
    }

    /// The rules, then the role and profile, then this document's stable context, always in this order.
    static func systemPrompt(rules: String, partner: [String] = [], title: String?, documents: [SessionDocument],
                             current: DocumentHandle?, headings: [String], overview: String?) -> String {
        var parts = [rules] + partner
        if let title, !title.isEmpty { parts.append("Document: \(title)") }
        if !documents.isEmpty {
            let list = documents.map { "\($0.handle) = \($0.name)" + ($0.handle == current ? " (this tab)" : "") }
            parts.append("Documents in this session:\n" + list.joined(separator: "\n"))
        }
        if !headings.isEmpty { parts.append("Outline:\n" + headings.map { "- \($0)" }.joined(separator: "\n")) }
        if let overview, !overview.isEmpty { parts.append("Overview of the whole document (prepared earlier):\n" + overview) }
        return parts.joined(separator: "\n\n")
    }

    /// What changes from question to question; the passage and the question come last.
    static func userMessage(nearest: String?, page: Int?, before: String, after: String, quote: String?, question: String,
                            answer: String? = nil, memory: [String] = [], pages: [SelectedPage] = [], area: String? = nil) -> String {
        var parts: [String] = []
        if !memory.isEmpty { parts.append("Session notes (recorded earlier in this session):\n" + memory.joined(separator: "\n")) }
        if !pages.isEmpty {
            let blocks = pages.map { "[p.\($0.page + 1)]\n\($0.text)" }
            parts.append("Other pages of the document that match the question:\n<<<\n" + blocks.joined(separator: "\n\n") + "\n>>>")
        }
        if let answer, !answer.isEmpty {
            parts.append("The passage below was selected in this earlier answer (the whole answer, for context):\n<<<\n\(answer)\n>>>")
        }
        var here: [String] = []
        if let page { here.append("Page: \(page)") }
        if let nearest, !nearest.isEmpty { here.append("Current section: \(nearest)") }
        if !here.isEmpty { parts.append(here.joined(separator: "\n")) }
        if !(before.isEmpty && after.isEmpty) {
            var around = "Text around the passage:\n<<<\n"
            around += before
            if let quote, !quote.isEmpty { around += "\n[[passage]]\n" }
            around += after
            around += "\n>>>"
            parts.append(around)
        }
        if let area { parts.append(area) }
        if let quote, !quote.isEmpty { parts.append("Passage:\n<<<\n\(quote)\n>>>") }
        parts.append(question)
        return parts.joined(separator: "\n\n")
    }

    // MARK: Box and ask

    /// One short line telling the model the user boxed an area, and what is inside / next to it.
    static func areaLine(page: Int, caption: String?, hasImage: Bool, hasText: Bool) -> String {
        var line = "The user drew a box around an area on page \(page)"
        line += hasImage ? " (the attached picture shows it as a red rectangle)." : "."
        if let caption, !caption.isEmpty { line += " Nearest caption: \u{201C}\(caption)\u{201D}." }
        line += hasText ? " The passage below is the text inside the box." : " The box holds no selectable text (a picture, chart or scan)."
        return line
    }
}

/// A line of page text with its bounds in page space (origin bottom-left), for finding a caption.
public struct CaptionLine: Sendable, Equatable {
    public var text: String
    public var bounds: CGRect
    public init(text: String, bounds: CGRect) {
        self.text = text
        self.bounds = bounds
    }
}

public enum AreaCaption {
    /// How far (points) above or below the box a caption may sit.
    public static let reach: CGFloat = 120
    static var start: Regex<Substring> { /^\s*(?:(?:Figure|Fig\.?|Table)\s*[0-9IVX]|[图表]\s*[0-9一二三四五六七八九十])/ }

    /// The closest line starting with Figure/Fig./Table/图/表 within `reach` points above or below the box.
    public static func nearest(lines: [CaptionLine], box: CGRect) -> String? {
        var best: (distance: CGFloat, text: String)?
        for line in lines where line.text.firstMatch(of: start) != nil {
            let gap = max(line.bounds.minY - box.maxY, box.minY - line.bounds.maxY, 0)
            guard gap <= reach else { continue }
            if best == nil || gap < best!.distance { best = (gap, line.text) }
        }
        guard let text = best?.text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return text.count > 200 ? String(text.prefix(200)) + "\u{2026}" : text
    }
}

/// Keeps the box picture under the providers' size limits (about 5 MB per image once base64-encoded).
public enum AreaImageFit {
    /// Largest PNG we send, in bytes (3.75 MB raw is 5 MB as base64).
    public static let maxBytes = 3_750_000
    static let minSide = 320

    /// Renders at `startSide`, and while the PNG is too big renders again with a smaller long side (scaled by the
    /// size ratio, never by less than 10 %), down to `minSide`. `render` returns nil when drawing fails.
    public static func fit(startSide: Int, maxBytes: Int = AreaImageFit.maxBytes,
                           render: (Int) -> (png: Data, width: Int, height: Int)?) -> (png: Data, width: Int, height: Int)? {
        var side = startSide
        var last = render(side)
        while let current = last, current.png.count > maxBytes, side > minSide {
            let ratio = (Double(maxBytes) / Double(current.png.count)).squareRoot() * 0.92
            side = max(minSide, Int(Double(side) * min(ratio, 0.9)))
            last = render(side)
        }
        return last
    }
}

// MARK: Answer limits (owner decision 2026-12-10)

extension ModelRequest {
    /// Thinking, answer length and first-answer deadline, by kind. Translate never thinks. On local models Explain
    /// doesn't think either, and every request gets `localAnswerDeadline`; a retry after running out of room
    /// doubles the limit once at most. Online questions keep the old limits.
    public mutating func applyLimits(isLocal: Bool, thinks: Bool, attempt: Int = 0) {
        let short = kind == .translate || (isLocal && kind == .explain)
        thinking = short ? .off : .auto
        answerDeadline = isLocal ? ModelRequest.localAnswerDeadline : nil
        if isLocal {
            let retry = min(max(0, attempt), 1)
            maxTokens = short ? ModelRequest.shortAnswerMaxTokens << retry
                : ModelRequest.tokenLimit(isLocal: true, thinks: thinks, attempt: retry)
        } else {
            maxTokens = ModelRequest.tokenLimit(isLocal: false, thinks: thinks, attempt: attempt)
        }
    }
}
