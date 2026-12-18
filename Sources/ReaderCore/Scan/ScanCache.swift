import Foundation

/// What was recognised on scanned pages, kept per document (keyed by the file's content hash) in Application Support, so
/// reopening a scan doesn't recognise it again. Never written next to the user's file (C16); writes are atomic (C15).
public enum ScanCache {
    /// `~/Library/Application Support/Glossar/Scans`.
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossar/Scans", isDirectory: true)
    }

    private struct File: Codable {
        var version = 1
        var pages: [Int: [RecognizedLine]]
    }

    private static func url(key: String, in directory: URL) -> URL {
        directory.appendingPathComponent(key.filter { $0.isHexDigit } + ".json")
    }

    /// The pages recognised earlier (empty when there is no usable file).
    public static func load(key: String, in directory: URL = defaultDirectory) -> [Int: [RecognizedLine]] {
        guard let data = try? Data(contentsOf: url(key: key, in: directory)),
              let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { return [:] }
        return file.pages
    }

    /// Adds `pages` to what is stored for this document. A page with no words is stored too (as an empty list).
    public static func save(_ pages: [Int: [RecognizedLine]], key: String, in directory: URL = defaultDirectory) {
        guard !pages.isEmpty else { return }
        let merged = load(key: key, in: directory).merging(pages) { _, new in new }
        guard let data = try? JSONEncoder().encode(File(pages: merged)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(key: key, in: directory), options: .atomic)
    }
}
