import CoreGraphics
import Foundation

// Stage 6, Worker 4: one saved chat per document (IDEAS.md §4), as JSON in
// ~/Library/Application Support/Glossar/Chats/<document key>.json. Only what the user saw as finished:
// role, text, kind, quote (text/page/source) and done/stopped. Never reasoning, pictures, failed or streaming
// answers, session memory or keys.

public struct SavedChat: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Most messages kept on disk (the newest ones).
    public static let messageCap = 200

    public var version: Int
    public var messages: [SavedChatMessage]

    public init(messages: [SavedChatMessage]) {
        self.version = Self.currentVersion
        self.messages = messages
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Nil for unreadable files or a newer format.
    public static func decode(_ data: Data) -> SavedChat? {
        guard let chat = try? JSONDecoder().decode(SavedChat.self, from: data), chat.version <= currentVersion else { return nil }
        return chat
    }

    /// A file name for a document key (hex hash in practice; anything else is made safe).
    public static func fileName(forKey key: String) -> String {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" }
        return String(safe.prefix(128)) + ".json"
    }
}

public struct SavedChatMessage: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case done, stopped }

    public var id: UUID
    public var role: ChatRole
    public var text: String
    public var kind: RequestKind
    public var quote: SavedQuote?
    public var state: State
    /// Answers given under a non-default reading-partner role: the role's id and name (no instruction), for the
    /// small role tag. Optional, so older files still load.
    public var partnerRole: PartnerRole?

    public init(id: UUID, role: ChatRole, text: String, kind: RequestKind, quote: SavedQuote?, state: State,
                partnerRole: PartnerRole? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.kind = kind
        self.quote = quote
        self.state = state
        self.partnerRole = partnerRole.map { PartnerRole(id: $0.id, name: $0.name, instruction: "") }
    }

    // Role and kind are stored as their raw strings (no Codable conformance added to the shared enums).
    private enum CodingKeys: String, CodingKey { case id, role, text, kind, quote, state, partnerRole }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        guard let r = ChatRole(rawValue: try c.decode(String.self, forKey: .role)),
              let k = RequestKind(rawValue: try c.decode(String.self, forKey: .kind)) else {
            throw DecodingError.dataCorruptedError(forKey: .role, in: c, debugDescription: "Unknown role or kind")
        }
        role = r
        kind = k
        text = try c.decode(String.self, forKey: .text)
        quote = try c.decodeIfPresent(SavedQuote.self, forKey: .quote)
        state = try c.decode(State.self, forKey: .state)
        partnerRole = try? c.decodeIfPresent(PartnerRole.self, forKey: .partnerRole)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role.rawValue, forKey: .role)
        try c.encode(text, forKey: .text)
        try c.encode(kind.rawValue, forKey: .kind)
        try c.encodeIfPresent(quote, forKey: .quote)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(partnerRole, forKey: .partnerRole)
    }
}

/// A quote without its picture: box quotes keep page, rect and inner text (the thumbnail is not saved).
public struct SavedQuote: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case page, answer, area }

    public var text: String
    public var page: Int
    public var wasCut: Bool
    public var source: Source
    /// `.answer`: the id of the answer it was selected in.
    public var answerID: UUID?
    /// `.area`: the box in page space.
    public var rect: CGRect?

    public init(_ quote: QuoteRef) {
        text = quote.text
        page = quote.pageIndex
        wasCut = quote.wasCut
        switch quote.source {
        case .page: source = .page
        case .answer(let id): source = .answer; answerID = id
        case .area(_, let r, _, _): source = .area; rect = r
        }
    }

    public var quoteRef: QuoteRef {
        var ref: QuoteRef
        switch source {
        case .answer:
            ref = QuoteRef(selection: text, answer: answerID ?? UUID())
        case .area:
            ref = QuoteRef(area: rect ?? .zero, pageIndex: page, thumbnail: Data(), innerText: text)
        case .page:
            ref = QuoteRef(selection: text, pageIndex: page)
        }
        ref.wasCut = wasCut
        return ref
    }
}


/// Turns the visible chat into what is saved: finished (done/stopped, non-empty) answers and the questions that
/// got them. A question without a finished answer (failed, streaming, waiting) is left out with its answer.
public enum SavedChatBuilder {
    public struct Item: Sendable {
        public var id: UUID
        public var role: ChatRole
        public var text: String
        public var kind: RequestKind
        public var quote: QuoteRef?
        /// nil = not finished (waiting, streaming, failed): not saved.
        public var finished: SavedChatMessage.State?
        /// The answer's non-default reading-partner role (see `SavedChatMessage.partnerRole`).
        public var partnerRole: PartnerRole?

        public init(id: UUID, role: ChatRole, text: String, kind: RequestKind, quote: QuoteRef?, finished: SavedChatMessage.State?) {
            self.id = id
            self.role = role
            self.text = text
            self.kind = kind
            self.quote = quote
            self.finished = finished
        }
    }

    public static func build(_ items: [Item]) -> SavedChat {
        var out: [SavedChatMessage] = []
        var i = 0
        while i < items.count {
            let m = items[i]
            if m.role == .user {
                let next = i + 1 < items.count ? items[i + 1] : nil
                if let a = next, a.role == .assistant, let state = a.finished, !clean(a.text).isEmpty {
                    out.append(SavedChatMessage(id: m.id, role: .user, text: m.text, kind: m.kind, quote: m.quote.map(SavedQuote.init), state: .done))
                    out.append(SavedChatMessage(id: a.id, role: .assistant, text: clean(a.text), kind: a.kind, quote: nil, state: state, partnerRole: a.partnerRole))
                    i += 2
                    continue
                }
            }
            i += 1
        }
        if out.count > SavedChat.messageCap {
            out = Array(out.suffix(SavedChat.messageCap))
            if out.first?.role == .assistant { out.removeFirst() }
        }
        return SavedChat(messages: out)
    }

    /// The answer without its session-memory block (memory stays RAM-only, §4c).
    public static func clean(_ text: String) -> String {
        guard let r = text.range(of: AnswerMarkup.memoryOpen) else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(text[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
