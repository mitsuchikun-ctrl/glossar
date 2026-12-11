import Foundation
import Observation

// SHARED, FROZEN (Stage 2 Step 0). Contract: specs/stage2-interfaces.md §5.

/// One topic session's memory (one per window tab group). Main actor, RAM only: never persisted.
/// Which notes fit into a request is decided by the ContextBuilder (Worker B), not here.
@MainActor
@Observable
public final class SessionMemory {
    /// Oldest notes are dropped past this.
    public static let maxNotes = 40

    public private(set) var notes: [MemoryNote] = []

    public init() {}

    /// Appends notes, skipping empty ones and duplicates (same text, ignoring case and spacing).
    public func add(_ new: [MemoryNote]) {
        var seen = Set(notes.map { Self.key($0.text) })
        for note in new {
            let k = Self.key(note.text)
            guard !k.isEmpty, seen.insert(k).inserted else { continue }
            notes.append(note)
        }
        if notes.count > Self.maxNotes { notes.removeFirst(notes.count - Self.maxNotes) }
    }

    public func remove(id: MemoryNote.ID) {
        notes.removeAll { $0.id == id }
    }

    public func removeAll() {
        notes = []
    }

    private static func key(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
