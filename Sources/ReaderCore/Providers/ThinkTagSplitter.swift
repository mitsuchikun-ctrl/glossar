import Foundation

/// Splits streamed content that carries reasoning inline as `<think>…</think>` into `.thinking` and `.text`
/// events. Tags may be cut across chunks, so a possible partial tag is held back until it resolves.
/// Text right after `</think>` loses its leading whitespace (models put a blank line there).
/// `dropStrayClose`: a `</think>` with no `<think>` before it is dropped (the open tag was in our prefill).
public struct ThinkTagSplitter: Sendable {
    private static let open = "<think>"
    private static let close = "</think>"

    private var inThink = false
    private var buffer = ""
    private var trimLeading = false
    private let dropStrayClose: Bool

    public init(dropStrayClose: Bool = false) {
        self.dropStrayClose = dropStrayClose
    }

    public mutating func feed(_ chunk: String) -> [StreamEvent] {
        buffer += chunk
        var events: [StreamEvent] = []
        while true {
            let tags = inThink ? [Self.close] : (dropStrayClose ? [Self.open, Self.close] : [Self.open])
            let found = tags.compactMap { tag in buffer.range(of: tag).map { (tag, $0) } }
                .min { $0.1.lowerBound < $1.1.lowerBound }
            if let (tag, range) = found {
                emit(String(buffer[..<range.lowerBound]), into: &events)
                buffer = String(buffer[range.upperBound...])
                if tag == Self.close && !inThink {
                    trimLeading = true // stray close: drop it, stay in text
                } else {
                    inThink.toggle()
                    if !inThink { trimLeading = true }
                }
                continue
            }
            // Hold back the longest tail that could still become a tag.
            var hold = 0
            for tag in tags {
                for n in stride(from: min(tag.count - 1, buffer.count), through: 1, by: -1) where buffer.hasSuffix(tag.prefix(n)) {
                    hold = max(hold, n)
                    break
                }
            }
            let ready = String(buffer.dropLast(hold))
            buffer = String(buffer.suffix(hold))
            emit(ready, into: &events)
            return events
        }
    }

    /// End of stream: whatever is still held back was not a tag after all.
    public mutating func flush() -> [StreamEvent] {
        var events: [StreamEvent] = []
        let rest = buffer
        buffer = ""
        emit(rest, into: &events)
        return events
    }

    private mutating func emit(_ piece: String, into events: inout [StreamEvent]) {
        var piece = piece
        if !inThink && trimLeading {
            piece = String(piece.drop(while: \.isWhitespace))
            if !piece.isEmpty { trimLeading = false }
        }
        guard !piece.isEmpty else { return }
        events.append(inThink ? .thinking(piece) : .text(piece))
    }
}
