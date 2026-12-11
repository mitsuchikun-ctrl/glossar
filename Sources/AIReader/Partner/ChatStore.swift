import Foundation
import ReaderCore

/// Saved chats, one JSON file per document: `~/Library/Application Support/Glossar/Chats/<document key>.json`
/// (IDEAS.md §4). Reads and writes run off the main thread; writes are atomic (C15). Nothing in `--demo`.
enum ChatStore {
    static var isEnabled: Bool { !LaunchOptions.isDemo }

    nonisolated static func fileURL(forKey key: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Glossar/Chats", isDirectory: true)
            .appendingPathComponent(SavedChat.fileName(forKey: key))
    }

    static func load(key: String) async -> SavedChat? {
        guard isEnabled else { return nil }
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: fileURL(forKey: key)) else { return nil }
            return SavedChat.decode(data)
        }.value
    }

    /// Writes the chat, or deletes the file when there is nothing to keep.
    static func save(_ chat: SavedChat, key: String) async {
        guard isEnabled else { return }
        await Task.detached(priority: .utility) { write(chat, key: key) }.value
    }

    /// Synchronous variant for window close (the app may quit right after).
    static func saveNow(_ chat: SavedChat, key: String) {
        guard isEnabled else { return }
        write(chat, key: key)
    }

    nonisolated private static func write(_ chat: SavedChat, key: String) {
        let url = fileURL(forKey: key)
        if chat.messages.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? chat.encoded() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
    }
}
