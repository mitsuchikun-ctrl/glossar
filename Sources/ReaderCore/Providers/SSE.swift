import Foundation

public struct SSEEvent: Sendable, Equatable {
    public var name: String?
    public var data: String
}

/// Line-based Server-Sent-Events reader. `URLSession.bytes(...).lines` drops blank lines, so each
/// `data:` line is treated as one event (every provider here sends single-line JSON payloads).
public struct SSEParser: Sendable {
    private var pendingName: String?
    public init() {}

    public mutating func feed(line: String) -> SSEEvent? {
        if line.hasPrefix(":") { return nil } // comment / keep-alive
        if line.hasPrefix("event:") {
            pendingName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return nil
        }
        if line.hasPrefix("data:") {
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            defer { pendingName = nil }
            return SSEEvent(name: pendingName, data: data)
        }
        return nil
    }
}
