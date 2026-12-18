import Foundation
import Observation
import ReaderCore

/// Saved notes per document (one Markdown file each) and the vocabulary list.
///
/// The Markdown files in `~/Documents/Glossar Notes/` are written for the user (Obsidian, Typora…); the app
/// keeps its own copy as JSON in Application Support so notes survive relaunch and can be deleted. Every write is
/// atomic and runs on a background queue, in order (C7, C15).
@MainActor @Observable
final class NoteStore {
    static let shared = NoteStore()

    private(set) var vocabulary: [VocabularyEntry] = []
    private(set) var all: [SavedNote] = []
    /// Bumped when the notes change (saved highlights redraw).
    private(set) var revision = 0

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let writer = DispatchQueue(label: "Glossar.NoteStore.writer", qos: .utility)

    private init() {
        let dataURL = Self.dataFolder
        loadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> ([SavedNote], [VocabularyEntry]) in
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let notes: [SavedNote] = Self.load("notes.json", in: dataURL, decoder: decoder) ?? []
                let words: [VocabularyEntry] = Self.load("vocabulary.json", in: dataURL, decoder: decoder) ?? []
                return (notes, words)
            }.value
            guard let self else { return }
            // Answers saved before the </think> fix kept a stray tag: store them clean (the file is rewritten once).
            var stored = loaded.0
            var dirty: [SavedNote] = []
            for i in stored.indices {
                if let clean = NoteRules.cleaned(stored[i]) { stored[i] = clean; dirty.append(clean) }
            }
            // Anything saved while loading stays (it's newer).
            self.all = stored + self.all.filter { n in !stored.contains { $0.id == n.id } }
            self.vocabulary = loaded.1 + self.vocabulary.filter { v in !loaded.1.contains { $0.id == v.id } }
            self.revision += 1
            var rewritten: [String] = []
            for note in dirty where !rewritten.contains(where: { NoteRules.sharesNotesFile($0, note.documentName) }) {
                rewritten.append(note.documentName)
                self.writeNotes(touching: note)
            }
        }
    }

    /// Waits until the saved notes are read from disk (they load in the background at first use).
    func loaded() async { await loadTask?.value }

    func notes(forDocumentAt path: String?, named name: String) -> [SavedNote] {
        all.filter { Self.belongs($0, path: path, name: name) }
    }

    /// Same document, same quote and same saved text: saving it again does nothing.
    func contains(_ note: SavedNote) -> Bool {
        all.contains { Self.isSame($0, note) }
    }

    func save(_ note: SavedNote) {
        guard !contains(note) else { return }
        all.append(note)
        revision += 1
        persistNotes(touching: note)
    }

    /// The pin clicked again: removes the note that `contains` finds.
    func unsave(_ note: SavedNote) {
        guard let saved = all.first(where: { Self.isSame($0, note) }) else { return }
        delete(saved)
    }

    /// Deletes a note; returns where it was, so Undo can put it back in place.
    @discardableResult
    func delete(_ note: SavedNote) -> Int? {
        guard let index = all.firstIndex(where: { $0.id == note.id }) else { return nil }
        all.remove(at: index)
        revision += 1
        persistNotes(touching: note)
        return index
    }

    /// Undo of `delete`: the same note (same id) back at its old place.
    func restore(_ note: SavedNote, at index: Int) {
        guard !all.contains(where: { $0.id == note.id }) else { return }
        all.insert(note, at: min(max(0, index), all.count))
        revision += 1
        persistNotes(touching: note)
    }

    func hasVocabulary(_ term: String) -> Bool {
        vocabulary.contains { Self.key($0.term) == Self.key(term) }
    }

    func addVocabulary(_ entry: VocabularyEntry) {
        guard !hasVocabulary(entry.term) else { return }
        vocabulary.append(entry)
        Task { [weak self] in
            await self?.loaded()
            self?.writeVocabulary()
        }
    }

    func removeVocabulary(_ term: String) {
        guard hasVocabulary(term) else { return }
        vocabulary.removeAll { Self.key($0.term) == Self.key(term) }
        Task { [weak self] in
            await self?.loaded()
            self?.writeVocabulary()
        }
    }

    private func writeVocabulary() {
        let json = Self.encode(vocabulary)
        let markdown = NotesMarkdown.vocabulary(vocabulary)
        let folder = Self.notesFolder, data = Self.dataFolder, remember = !LaunchOptions.isDemo
        writer.async {
            Self.write(json, to: data.appendingPathComponent("vocabulary.json"))
            Self.writeMarkdown(Data(markdown.utf8), to: folder.appendingPathComponent("Vocabulary.md"), remember: remember)
        }
    }

    /// The Markdown file the notes of this document live in.
    /// Names that differ only in case ("Report.pdf", "report.pdf") share one file, named after the first saved one,
    /// so case-sensitive and case-insensitive disks behave the same.
    func noteFileURL(forDocumentNamed name: String) -> URL {
        let first = all.first { NoteRules.sharesNotesFile($0.documentName, name) }?.documentName ?? name
        return Self.notesFolder.appendingPathComponent(NoteRules.fileStem(first) + ".md")
    }

    /// `~/Documents/Glossar Notes/` (created when the first note is saved).
    static var notesFolder: URL {
        // A demo run never touches the user's real notes (C20): saving, unpinning and deleting stay in a temp folder.
        if LaunchOptions.isDemo { return demoFolder.appendingPathComponent("Glossar Notes", isDirectory: true) }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossar Notes", isDirectory: true)
    }

    /// One temporary folder per demo run.
    private static let demoFolder: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("Glossar-demo-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    // MARK: Private

    /// Never writes before the saved notes are read (an early save must not overwrite the file with one note).
    private func persistNotes(touching note: SavedNote) {
        Task { [weak self] in
            await self?.loaded()
            self?.writeNotes(touching: note)
        }
    }

    private func writeNotes(touching note: SavedNote) {
        let json = Self.encode(all)
        let fileURL = noteFileURL(forDocumentNamed: note.documentName)
        // Two documents with the same name (any case) share one file; it lists both.
        let mine = all.filter { NoteRules.sharesNotesFile($0.documentName, note.documentName) }
        let markdown = mine.isEmpty ? nil : NotesMarkdown.document(mine, title: mine[0].documentName)
        let data = Self.dataFolder, remember = !LaunchOptions.isDemo
        writer.async {
            Self.write(json, to: data.appendingPathComponent("notes.json"))
            if let markdown {
                Self.writeMarkdown(Data(markdown.utf8), to: fileURL, remember: remember)
            } else {
                // The last note of this document was deleted: the file goes to the Trash, never away for good,
                // so anything the user added in Obsidian or Typora can be recovered.
                try? FileManager.default.trashItem(at: fileURL, resultingItemURL: nil)
            }
        }
    }

    private static var dataFolder: URL {
        if LaunchOptions.isDemo { return demoFolder.appendingPathComponent("Notes", isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossar/Notes", isDirectory: true)
    }

    /// Reads a JSON list. A file that exists but can't be read is moved aside (`notes.corrupt-<date>.json`) instead of
    /// being overwritten by the next save, so nothing is lost.
    nonisolated private static func load<T: Decodable>(_ name: String, in folder: URL, decoder: JSONDecoder) -> T? {
        let url = folder.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let value = try? decoder.decode(T.self, from: data) { return value }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let base = (name as NSString).deletingPathExtension
        try? FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("\(base).corrupt-\(stamp).json"))
        return nil
    }

    /// Writes a note's Markdown file. If the user edited the file since Glossar last wrote it (e.g. in Obsidian), their
    /// version is kept as "<name> (edited <date>).md" first.
    nonisolated private static func writeMarkdown(_ data: Data, to url: URL, remember: Bool) {
        let key = "notes.lastWritten.\(url.path.lowercased())" // one file on a case-insensitive disk
        if let existing = try? Data(contentsOf: url),
           let last = UserDefaults.standard.string(forKey: key), last != Self.digest(existing) {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let name = url.deletingPathExtension().lastPathComponent
            try? FileManager.default.copyItem(at: url, to: url.deletingLastPathComponent()
                .appendingPathComponent("\(name) (edited \(stamp)).md"))
        }
        write(data, to: url)
        if remember { UserDefaults.standard.set(digest(data), forKey: key) } // C20
    }

    nonisolated private static func digest(_ data: Data) -> String {
        var hash: UInt64 = 1469598103934665603 // FNV-1a: enough to notice an edit
        for byte in data { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 16)
    }

    nonisolated private static func write(_ data: Data?, to url: URL) {
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(value)
    }

    private static func belongs(_ note: SavedNote, path: String?, name: String) -> Bool {
        if let path, let own = note.documentPath { return own == path }
        return note.documentName == name
    }

    private static func isSame(_ a: SavedNote, _ b: SavedNote) -> Bool {
        belongs(a, path: b.documentPath, name: b.documentName) && a.pageIndex == b.pageIndex
            && key(a.quote ?? "") == key(b.quote ?? "")
            && key(NoteRules.strippingStrayThinkTags(a.answer)) == key(NoteRules.strippingStrayThinkTags(b.answer))
    }

    private static func key(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
