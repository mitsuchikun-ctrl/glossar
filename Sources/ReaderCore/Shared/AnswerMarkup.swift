import Foundation

// SHARED, FROZEN (Stage 2 Step 0). Contract and exact model-facing format: specs/stage2-interfaces.md §4.

/// Wire format the model is asked to write (parsed by `AnswerParser`, Worker B).
///
///     Quote:   [[p.12: exact words from the document]]      (this tab's document)
///              [[D2 p.3: exact words]]                       (another document of the session)
///     Memory:  <memory>
///              - [p.12] CPCA Nov NEV retail: 1.32 M units
///              - [D2 p.3] CABIA Nov installs: 76.5 GWh
///              - User concluded both sources agree within 2%
///              </memory>                                     (last thing in the answer; Explain/Ask only)
public enum AnswerMarkup {
    public static let quoteOpen = "[["
    public static let quoteClose = "]]"
    public static let memoryOpen = "<memory>"
    public static let memoryClose = "</memory>"
    public static let maxMemoryNotesPerAnswer = 3
    public static let maxMemoryNoteChars = 160
}

/// Full rules for online models, the short form for local ones (IDEAS §4a).
public enum AnswerRuleStyle: Sendable, Equatable {
    case full, short
}

/// A document's id inside one topic session: "D1", "D2", … in the order tabs joined. Stable for the session.
public struct DocumentHandle: Hashable, Sendable, CustomStringConvertible {
    public let number: Int
    public init(_ number: Int) { self.number = number }
    /// Parses "D2" / "d2".
    public init?(token: String) {
        let t = token.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2, t.first == "D" || t.first == "d", let n = Int(t.dropFirst()), n > 0 else { return nil }
        self.number = n
    }
    public var description: String { "D\(number)" }
}

/// A document the session knows, as listed to the model ("D2 = CABIA Nov.pdf").
public struct SessionDocument: Sendable, Equatable {
    public var handle: DocumentHandle
    public var name: String
    public init(handle: DocumentHandle, name: String) {
        self.handle = handle
        self.name = name
    }
}

/// A quote as the model wrote it.
public struct QuoteMark: Sendable, Equatable, Hashable {
    public var text: String
    /// 1-based, as written.
    public var page: Int
    /// nil = the document of the tab that asked.
    public var document: DocumentHandle?
    public init(text: String, page: Int, document: DocumentHandle?) {
        self.text = text
        self.page = page
        self.document = document
    }
}

/// Where a verified quote is in the real text: a range in `PDFPage.string` of that page (UTF-16 units),
/// so `page.selection(for: NSRange(location:length:))` gives the passage to jump to, flash or highlight.
public struct QuoteMatch: Sendable, Equatable, Hashable {
    public var document: DocumentHandle
    public var pageIndex: Int
    public var location: Int
    public var length: Int
    public init(document: DocumentHandle, pageIndex: Int, location: Int, length: Int) {
        self.document = document
        self.pageIndex = pageIndex
        self.location = location
        self.length = length
    }
}

public enum AnswerSegment: Sendable, Equatable {
    /// Markdown text, shown as is.
    case text(String)
    /// `match == nil`: not (yet) verified → shown as plain text, no link (honesty check).
    case quote(QuoteMark, match: QuoteMatch?)
}

/// An answer after parsing: what to show, plus the memory notes to record (already stripped from display).
public struct ParsedAnswer: Sendable, Equatable {
    public var segments: [AnswerSegment]
    public var memory: [MemoryNote]
    public init(segments: [AnswerSegment], memory: [MemoryNote]) {
        self.segments = segments
        self.memory = memory
    }
    public var verifiedMatches: [QuoteMatch] {
        segments.compactMap { if case .quote(_, let m) = $0 { m } else { nil } }
    }
}

/// One short fact the AI recorded while answering. RAM only (never written to disk).
public struct MemoryNote: Identifiable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var text: String
    public var document: DocumentHandle?
    /// File name, filled in when recorded (the note outlives its tab).
    public var documentName: String?
    /// 1-based.
    public var page: Int?

    public init(id: UUID = UUID(), text: String, document: DocumentHandle? = nil, documentName: String? = nil, page: Int? = nil) {
        self.id = id
        self.text = text
        self.document = document
        self.documentName = documentName
        self.page = page
    }
}

/// Page text for quote verification. `DocumentTextIndex` conforms.
public protocol QuoteTextSource: Sendable {
    var pageCount: Int { get async }
    func pageText(_ index: Int) async -> String?
}

extension DocumentTextIndex: QuoteTextSource {}

/// Links in rendered answers: `aireader-quote:<segment index>`. The UI's `openURL` handler resolves the
/// index against the message's `ParsedAnswer.segments`.
public enum QuoteLink {
    public static let scheme = "aireader-quote"
    public static func url(segment: Int) -> URL { URL(string: "\(scheme):\(segment)")! }
    public static func segmentIndex(from url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}
