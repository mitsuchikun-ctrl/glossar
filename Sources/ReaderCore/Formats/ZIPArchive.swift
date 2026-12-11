import Compression
import Foundation

/// A small read-only ZIP reader for EPUB (and other OPC) files, entirely in memory.
/// Central directory only; entries are stored or raw DEFLATE (Apple's Compression framework). No ZIP64, no encryption.
/// Zip-bomb and path-traversal safe: entry names with "..", absolute paths or backslashes are dropped, and the
/// total uncompressed size is capped.
public struct ZIPArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public let path: String
        let method: UInt16
        let compressedSize: Int
        public let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    public enum Failure: Error, Equatable {
        /// Not a ZIP, truncated, or uses a feature this reader doesn't support.
        case malformed
        /// The archive would expand past the size cap.
        case tooLarge
    }

    /// Cap for everything the archive expands to (a long illustrated book is well under this; the whole book is
    /// unpacked to disk and laid out, so a larger one would take minutes and gigabytes anyway).
    public static let maxTotalSize = 300_000_000
    /// Cap for a single entry.
    public static let maxEntrySize = 300_000_000

    public let entries: [Entry]
    private let data: Data
    private let byPath: [String: Int]

    public init(data: Data) throws {
        self.data = data
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw Failure.malformed }
        // End of central directory: signature 0x06054b50, within the last 64 KB + 22 bytes.
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 65_535)
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.malformed }
        let count = Int(Self.u16(bytes, eocd + 10))
        let cdOffset = Int(Self.u32(bytes, eocd + 16))
        guard cdOffset < bytes.count else { throw Failure.malformed }

        var entries: [Entry] = []
        var total = 0
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= bytes.count, Self.u32(bytes, p) == 0x02014b50 else { throw Failure.malformed }
            let flags = Self.u16(bytes, p + 8)
            let method = Self.u16(bytes, p + 10)
            let csize = Int(Self.u32(bytes, p + 20))
            let usize = Int(Self.u32(bytes, p + 24))
            let nameLen = Int(Self.u16(bytes, p + 28))
            let extraLen = Int(Self.u16(bytes, p + 30))
            let commentLen = Int(Self.u16(bytes, p + 32))
            let offset = Int(Self.u32(bytes, p + 42))
            guard p + 46 + nameLen <= bytes.count else { throw Failure.malformed }
            let nameBytes = bytes[(p + 46)..<(p + 46 + nameLen)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen

            // Directories, encrypted entries (bit 0) and unsafe names are skipped.
            guard !name.hasSuffix("/"), flags & 1 == 0, let path = Self.safePath(name) else { continue }
            guard usize <= Self.maxEntrySize else { throw Failure.tooLarge }
            total += usize
            guard total <= Self.maxTotalSize else { throw Failure.tooLarge }
            entries.append(Entry(path: path, method: method, compressedSize: csize, uncompressedSize: usize,
                                 localHeaderOffset: offset))
        }
        self.entries = entries
        var map: [String: Int] = [:]
        for (index, entry) in entries.enumerated() where map[entry.path] == nil { map[entry.path] = index }
        byPath = map
    }

    public func contains(_ path: String) -> Bool { byPath[path] != nil }

    /// The uncompressed bytes of `path`, or nil if there is no such entry.
    public func data(for path: String) throws -> Data? {
        guard let index = byPath[path] else { return nil }
        return try data(for: entries[index])
    }

    public func data(for entry: Entry) throws -> Data {
        let base = data.startIndex
        let h = entry.localHeaderOffset
        guard h >= 0, h + 30 <= data.count else { throw Failure.malformed }
        let header = [UInt8](data[(base + h)..<(base + h + 30)])
        guard Self.u32(header, 0) == 0x04034b50 else { throw Failure.malformed }
        let start = h + 30 + Int(Self.u16(header, 26)) + Int(Self.u16(header, 28))
        guard start + entry.compressedSize <= data.count else { throw Failure.malformed }
        let raw = data[(base + start)..<(base + start + entry.compressedSize)]
        switch entry.method {
        case 0:
            return Data(raw)
        case 8:
            if entry.uncompressedSize == 0 { return Data() }
            return try Self.inflate(Data(raw), size: entry.uncompressedSize)
        default:
            throw Failure.malformed
        }
    }

    // MARK: - Helpers

    /// Raw DEFLATE (RFC 1951) into exactly `size` bytes.
    static func inflate(_ input: Data, size: Int) throws -> Data {
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, size, s, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.malformed }
        return output
    }

    /// A normalized relative path, or nil for anything that could escape the archive root.
    static func safePath(_ name: String) -> String? {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return nil }
        var parts: [Substring] = []
        for part in name.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return nil }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
