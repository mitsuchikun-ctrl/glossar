import AppKit
import ReaderCore
import SwiftUI

// SHARED SIGNATURES (Stage 6 Step 0), implementation: Worker 1.

/// 📌 Save under a finished answer (whole answer, or the selected part of it).
struct SaveNoteButton: View {
    let message: ChatMessage
    @Environment(\.readerModel) private var model
    @State private var justSaved = false
    @State private var justAddedWord = false

    private var store: NoteStore { NoteStore.shared }

    var body: some View {
        if let model, let note = NoteDraft.note(for: message, in: model) {
            HStack(spacing: 4) {
                saveButton(note, model: model)
                if let term = NoteDraft.vocabularyTerm(for: message, in: model) {
                    vocabularyButton(term, answer: note.answer, model: model)
                }
            }
            .buttonStyle(.quietIcon) // same tone as Share
        }
    }

    private func saveButton(_ note: SavedNote, model: ReaderModel) -> some View {
        let saved = store.contains(note)
        let partial = NoteDraft.selectedPart(of: message, in: model) != nil
        let title = saved ? L10n.tr("Saved") : (partial ? L10n.tr("Save Selection") : L10n.tr("Save"))
        return Button {
            store.save(note)
            flash($justSaved)
        } label: {
            Label(title, systemImage: saved ? "pin.fill" : "pin")
                .symbolEffect(.bounce, value: justSaved)
        }
        .disabled(saved)
        .help(partial ? L10n.tr("Save the selected part to this document's notes")
                      : L10n.tr("Save to this document's notes"))
        .accessibilityLabel(title)
    }

    private func vocabularyButton(_ term: String, answer: String, model: ReaderModel) -> some View {
        let added = store.hasVocabulary(term)
        let title = added ? L10n.tr("In Vocabulary") : L10n.tr("Add to Vocabulary")
        return Button {
            let quote = NoteDraft.userMessage(before: message, in: model)?.quote
            let pageIndex = quote?.isFromAnswer == false ? quote?.pageIndex : nil
            let index = model.textIndex
            let name = model.documentName
            Task {
                var sentence: String?
                if let pageIndex, let text = await index?.pageText(pageIndex) {
                    sentence = NoteRules.sentence(containing: term, in: text)
                }
                store.addVocabulary(VocabularyEntry(term: term, meaning: NoteRules.firstSentence(answer),
                                                    sentence: sentence, documentName: name))
                flash($justAddedWord)
            }
        } label: {
            Label(title, systemImage: "character.book.closed")
                .symbolEffect(.bounce, value: justAddedWord)
        }
        .disabled(added)
        .help(L10n.tr("Add this word to Vocabulary.md"))
        .accessibilityLabel(title)
    }

    private func flash(_ flag: Binding<Bool>) {
        guard !Motion.reduce else { return }
        flag.wrappedValue.toggle()
    }
}

/// Builds the note for an answer: quote, question, page and the whole answer (or the selected part).
@MainActor
enum NoteDraft {
    static func userMessage(before message: ChatMessage, in model: ReaderModel) -> ChatMessage? {
        let messages = model.session.messages
        guard let i = messages.firstIndex(where: { $0.id == message.id }) else { return nil }
        return messages[..<i].last { $0.role == .user }
    }

    /// The words the user selected in this answer (they are the quote waiting in the input), if any.
    static func selectedPart(of message: ChatMessage, in model: ReaderModel) -> String? {
        guard let quote = model.session.quote, case .answer(let id) = quote.source, id == message.id else { return nil }
        let text = quote.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func note(for message: ChatMessage, in model: ReaderModel) -> SavedNote? {
        let answer = selectedPart(of: message, in: model) ?? message.contextText
        guard let answer, !answer.isEmpty else { return nil }
        let user = userMessage(before: message, in: model)
        let quote = user?.quote
        var pageIndex: Int?
        if let quote, !quote.isFromAnswer { pageIndex = quote.pageIndex }
        let question = user.map { $0.kind == .ask ? $0.text : L10n.tr($0.text) }
        return SavedNote(documentName: model.documentName, documentPath: model.fileURL?.path, pageIndex: pageIndex,
                         quote: quote.map(\.text), question: question, answer: answer)
    }

    /// The quote of an Explain answer when it is a word or short phrase.
    static func vocabularyTerm(for message: ChatMessage, in model: ReaderModel) -> String? {
        guard let user = userMessage(before: message, in: model), user.kind == .explain,
              let quote = user.quote, !quote.isArea,
              NoteRules.isVocabularyTerm(quote.text) else { return nil }
        return quote.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Sidebar header: one Notes icon toggle (D19; replaces the Chat | Notes switch). Selected = the notes panel is shown.
/// The count lives in the notes panel header.
struct NotesToggle: View {
    let model: ReaderModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = model.showsNotes
        Button {
            withAnimation(reduceMotion ? nil : Motion.quick) { model.showsNotes.toggle() }
        } label: {
            Image(systemName: "bookmark")
                .font(.callout)
                .frame(width: 26, height: 22)
                .background(selected ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .help(L10n.tr("Notes"))
        .accessibilityLabel(L10n.tr("Notes"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The notes of this document, shown in the sidebar instead of the chat.
struct NotesPanel: View {
    let model: ReaderModel
    @Environment(\.undoManager) private var undoManager

    private var notes: [SavedNote] {
        NoteStore.shared.notes(forDocumentAt: model.fileURL?.path, named: model.documentName)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if notes.isEmpty {
                VStack {
                    Spacer()
                    Text(L10n.tr("Save answers with \u{1F4CC} to collect them here."))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else {
                // A plain stack, not a List: a List adds its own row inset, and every left edge must sit on the 16 pt gutter.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(notes.reversed().enumerated()), id: \.element.id) { index, note in
                            if index > 0 { Divider() }
                            NoteRow(note: note, reveal: { model.revealPage($0) })
                                .padding(.vertical, 4)
                                .contextMenu {
                                    if let page = note.pageIndex {
                                        Button(L10n.tr("Go to Page")) { model.revealPage(page) }
                                    }
                                    Button(L10n.tr("Copy as Markdown")) { copy(note) }
                                    Divider()
                                    Button(L10n.tr("Delete"), role: .destructive) { delete(note) }
                                }
                                .accessibilityAction(named: L10n.tr("Delete")) { delete(note) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            // The Notes icon in the sidebar header already says "Notes": here just the count (owner decision 2026-12-10).
            Text(notes.count == 1 ? L10n.tr("1 note") : L10n.tr("%d notes", notes.count))
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button {
                revealInFinder()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.quietIcon)
            // Where the .md lives, and what happens to edits made there (U19: in the tooltip, not the empty state).
            .help(L10n.tr("Show in Finder. If you edit the notes file elsewhere, Glossar keeps your version as \u{201C}(edited \u{2026}).md\u{201D}."))
            .accessibilityLabel(L10n.tr("Show in Finder"))
            ShareNotesButton(model: model)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12) // the icons' 22 pt hit areas: their glyphs end on the 16 pt gutter
        .padding(.vertical, 6)
    }

    /// Edit → Undo Delete Note (⌘Z) puts it back; Redo deletes it again.
    private func delete(_ note: SavedNote) {
        Self.delete(note, undoManager: undoManager)
    }

    private static func delete(_ note: SavedNote, undoManager: UndoManager?) {
        var index: Int?
        withAnimation(Motion.reduce ? nil : Motion.quick) { index = NoteStore.shared.delete(note) }
        guard let index, let undoManager else { return }
        undoManager.registerUndo(withTarget: NoteStore.shared) { store in
            withAnimation(Motion.reduce ? nil : Motion.quick) { store.restore(note, at: index) }
            undoManager.registerUndo(withTarget: store) { _ in delete(note, undoManager: undoManager) }
            undoManager.setActionName(L10n.tr("Delete Note"))
        }
        undoManager.setActionName(L10n.tr("Delete Note"))
    }

    private func copy(_ note: SavedNote) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(NotesMarkdown.note(note), forType: .string)
    }

    private func revealInFinder() {
        let file = NoteStore.shared.noteFileURL(forDocumentNamed: model.documentName)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            let folder = NoteStore.notesFolder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }
}

private struct NoteRow: View {
    let note: SavedNote
    let reveal: (Int) -> Void
    /// Click a note to read all of it; click again to fold it.
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func toggle() { withAnimation(reduceMotion ? nil : Motion.quick) { expanded.toggle() } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { // same type and spacing as the chat
            HStack(spacing: 6) {
                if let page = note.pageIndex {
                    Button { reveal(page) } label: {
                        Text(L10n.tr("p.%d", page + 1))
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.tr("Go to Page"))
                }
                Spacer(minLength: 0)
                Button { toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help(expanded ? L10n.tr("Show less") : L10n.tr("Show the whole note"))
                .accessibilityLabel(expanded ? L10n.tr("Show less") : L10n.tr("Show the whole note"))
                .accessibilityValue(expanded ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
            }
            if let quote = note.quote, !quote.isEmpty {
                Text(quote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.quaternary).frame(width: 2)
                    }
            }
            if let question = note.question, !question.isEmpty {
                Text(question).font(.body.weight(.semibold)).lineLimit(2)
            }
            Text(ChatMessage.strippingStrayThinkTags(note.answer)).font(.body).lineLimit(expanded ? nil : 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // Mouse: click the note. Keyboard and VoiceOver: the chevron Button above (text stays selectable).
        .onTapGesture { toggle() }
        .textSelection(.enabled)
    }
}

/// Opens `glossar://open?file=…&page=…` links from notes.
enum NoteLinkHandler {
    @MainActor static func open(_ url: URL) {
        guard let link = NotesMarkdown.parseOpenLink(url) else { return }
        let file = URL(fileURLWithPath: link.path)
        let page = link.pageIndex
        NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, error in
            Task { @MainActor in
                if let error {
                    _ = NSApp.presentError(error)
                } else if let page {
                    await reveal(page: page, of: file)
                }
            }
        }
    }

    /// The window may still be loading the file: wait (up to ~6 s) until its pages are there, then jump.
    @MainActor private static func reveal(page: Int, of file: URL) async {
        let path = file.standardizedFileURL.path
        for _ in 0..<60 {
            let model = NSApp.windows.lazy.compactMap { TabRegistry.shared.model(for: $0) }
                .first { $0.fileURL?.standardizedFileURL.path == path }
            if let model, model.loadState == .ready, model.pdfView != nil, model.pageCount > 0 {
                model.revealPage(min(page, model.pageCount - 1))
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
