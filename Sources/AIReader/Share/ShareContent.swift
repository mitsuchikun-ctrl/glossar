import AppKit
import ReaderCore

// OWNER: Stage 6 Worker 2 (Share export). What is shared, depending on where Share was clicked (IDEAS §6).

/// The Markdown to share, plus what Glossar's own items need (file names, the part appended to an Obsidian note).
struct SharePayload {
    /// Mail subject; base of the suggested file name.
    var title: String
    var documentName: String
    /// The whole share: `# Document`, then the content. Pictures are still ```chart / ```mermaid / ```svg fences.
    var markdown: String
    /// The same content without the `# Document` title, appended to `<vault>/Glossar/<document>.md`.
    var part: String
    /// True when `part` is the document's whole notes (notes panel): the vault file is replaced, not appended to,
    /// so sharing twice never duplicates.
    var replacesVaultFile = false
    /// Save as Markdown's suggested name, without ".md" (nil: from the document name).
    var fileBase: String?
}

/// What File → Share… includes.
struct ShareOptions: Equatable {
    var notes = true
    var quotes = true
    var chat = true
    var vocabulary = false
}

enum ShareContent {
    // MARK: One answer

    static func answer(_ message: ChatMessage, model: ReaderModel?) -> SharePayload {
        let name = model?.documentName ?? L10n.tr("Document")
        let path = model?.fileURL?.path
        let shared = sharedAnswer(message, in: model?.session.messages ?? [], documentPath: path)
        let part = ShareMarkdown.answer(shared, level: 2, documentPath: path)
        return SharePayload(title: shared.question.map { name + " \u{2014} " + $0 } ?? name, documentName: name,
                            markdown: ShareMarkdown.single(shared, documentName: name, documentPath: path), part: part,
                            fileBase: ShareMarkdown.suggestedFileBase(documentName: name, question: shared.question))
    }

    /// The answer with the question and quote that led to it (the user message just before it).
    static func sharedAnswer(_ message: ChatMessage, in messages: [ChatMessage], documentPath: String?) -> SharedAnswer {
        let parsed = message.parsed ?? AnswerParser.parse(ChatMessage.strippingStrayThinkTags(message.text), isComplete: true)
        let body = ChatMessage.strippingStrayThinkTags(ShareMarkdown.answerBody(parsed, documentPath: documentPath))
        var question: String?
        var quote: QuoteRef?
        if let i = messages.firstIndex(where: { $0.id == message.id }), i > 0, messages[i - 1].role == .user {
            let user = messages[i - 1]
            question = user.kind == .ask ? user.text : L10n.tr(user.text)
            quote = user.quote
        }
        var page: Int?
        if let quote {
            switch quote.source {
            case .page, .area: page = quote.pageIndex + 1
            case .answer: page = nil
            }
        }
        return SharedAnswer(question: question, quote: quote?.text, quotePage: page, body: body)
    }

    // MARK: Notes panel

    static func notes(_ model: ReaderModel) -> [SavedNote] {
        NoteStore.shared.notes(forDocumentAt: model.fileURL?.path, named: model.documentName)
    }

    static func notesPayload(_ model: ReaderModel) -> SharePayload {
        let name = model.documentName
        let notes = notes(model)
        let section = ShareMarkdown.section(NotesMarkdown.document(notes, title: name), heading: L10n.tr("Notes"))
        return SharePayload(title: name, documentName: name,
                            markdown: ShareMarkdown.document(title: name, parts: [section]), part: section,
                            replacesVaultFile: true)
    }

    // MARK: File → Share…

    struct Counts: Equatable {
        var notes = 0, quotes = 0, chat = 0, vocabulary = 0
        var isEmpty: Bool { notes + quotes + chat + vocabulary == 0 }
    }

    static func counts(_ model: ReaderModel) -> Counts {
        Counts(notes: notes(model).count, quotes: quotes(model).count, chat: finishedAnswers(model).count,
               vocabulary: vocabulary(model).count)
    }

    static func documentPayload(_ model: ReaderModel, options: ShareOptions) -> SharePayload {
        let name = model.documentName
        let path = model.fileURL?.path
        var parts: [String] = []
        if options.notes {
            parts.append(ShareMarkdown.section(NotesMarkdown.document(notes(model), title: name), heading: L10n.tr("Notes")))
        }
        if options.quotes {
            parts.append(ShareMarkdown.quotes(quotes(model), heading: L10n.tr("Highlights"), documentPath: path))
        }
        if options.chat {
            let messages = model.session.messages
            let answers = finishedAnswers(model).map { sharedAnswer($0, in: messages, documentPath: path) }
            parts.append(ShareMarkdown.chat(answers, heading: L10n.tr("Chat"), documentPath: path))
        }
        if options.vocabulary {
            parts.append(ShareMarkdown.section(NotesMarkdown.vocabulary(vocabulary(model)), heading: L10n.tr("Vocabulary")))
        }
        let markdown = ShareMarkdown.document(title: name, parts: parts)
        let part = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return SharePayload(title: name, documentName: name, markdown: markdown, part: part)
    }

    private static func finishedAnswers(_ model: ReaderModel) -> [ChatMessage] {
        model.session.messages.filter { $0.role == .assistant && $0.state == .done && !$0.text.isEmpty }
    }

    /// Passages of this document the AI quoted and that were found on the page (the AI highlights).
    private static func quotes(_ model: ReaderModel) -> [SharedQuote] {
        var seen = Set<SharedQuote>()
        return finishedAnswers(model).flatMap { message -> [SharedQuote] in
            guard let parsed = message.parsed else { return [] }
            return parsed.segments.compactMap { segment in
                guard case .quote(let q, let match?) = segment, q.document == nil else { return nil }
                return SharedQuote(text: q.text, page: match.pageIndex + 1)
            }
        }.filter { seen.insert($0).inserted }
    }

    private static func vocabulary(_ model: ReaderModel) -> [VocabularyEntry] {
        NoteStore.shared.vocabulary.filter { $0.documentName == model.documentName }
    }
}
