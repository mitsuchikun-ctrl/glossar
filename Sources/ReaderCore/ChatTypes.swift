import CoreGraphics
import Foundation

// SHARED, FROZEN (Stage 2/3 Step 0). Contracts: specs/stage2-interfaces.md, specs/stage3-interfaces.md §1–2.

public enum RequestKind: String, Sendable, Equatable {
    case translate, explain, ask
}

public enum ChatRole: String, Sendable, Equatable {
    case user, assistant
}

public struct ChatTurn: Sendable, Equatable {
    public var role: ChatRole
    public var text: String
    public init(role: ChatRole, text: String) {
        self.role = role
        self.text = text
    }
}

/// Where a quote was selected: a page of the document, an earlier AI answer (that message's id), or a box the
/// user drew on a page (Box and ask).
public enum QuoteSource: Sendable, Equatable, Hashable {
    case page
    case answer(UUID)
    /// `page` 0-based; `rect` in PDF page space (points, origin bottom-left); `png` = thumbnail of the box area
    /// (long side at most `QuoteRef.areaThumbnailSide` px, shown in the chat); `innerText` = the text inside the box
    /// ("" on scans). The picture sent to the model is a separate `ImageAttachment` (whole page, box drawn on it).
    case area(page: Int, rect: CGRect, png: Data, innerText: String)
}

/// A passage the user selected in the document (or in an AI answer).
public struct QuoteRef: Sendable, Equatable, Hashable {
    /// Selections longer than this are cut ("Long selection: first part sent.").
    public static let maxChars = 4_000

    public var text: String
    public var pageIndex: Int
    public var wasCut: Bool
    public var wordCount: Int
    public var source: QuoteSource = .page

    public var isFromAnswer: Bool {
        if case .answer = source { return true }
        return false
    }

    /// Long side of the box thumbnail kept in `QuoteSource.area`, in pixels.
    public static let areaThumbnailSide = 480

    public var isArea: Bool {
        if case .area = source { return true }
        return false
    }

    /// A box drawn on a page. `text` is the text inside the box (cut like any selection).
    public init(area rect: CGRect, pageIndex: Int, thumbnail png: Data, innerText: String) {
        self.init(selection: innerText, pageIndex: pageIndex)
        self.source = .area(page: pageIndex, rect: rect, png: png, innerText: self.text)
    }

    /// A passage selected in an AI answer. `pageIndex` stays 0 and is not used.
    public init(selection: String, answer messageID: UUID) {
        self.init(selection: selection, pageIndex: 0)
        self.source = .answer(messageID)
    }

    public init(selection: String, pageIndex: Int) {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > Self.maxChars {
            self.text = String(trimmed.prefix(Self.maxChars))
            self.wasCut = true
        } else {
            self.text = trimmed
            self.wasCut = false
        }
        self.pageIndex = pageIndex
        self.wordCount = Language.wordCount(self.text)
    }
}

/// Whether the model may reason before answering.
public enum ThinkingMode: Sendable, Equatable {
    case auto
    case off
}

/// What a provider receives: instructions, the conversation, and a few fields the demo provider reads.
public struct ModelRequest: Sendable, Equatable {
    public var system: String
    /// Alternating user/assistant turns, ending with a user turn.
    public var turns: [ChatTurn]
    /// Answer length limit. `ContextBuilder` leaves the default; the app sets it with
    /// `ModelRequest.tokenLimit(isLocal:thinks:attempt:)`.
    public var maxTokens: Int
    public var kind: RequestKind
    /// The user's own words (not the assembled prompt). The demo provider reads `/err <case>` here.
    public var question: String
    public var quote: String?
    /// The whole document text, when the file is small enough to send whole. Providers put it FIRST in the system
    /// prompt (before `system`), byte-identical across requests, so server-side prompt caching can reuse it.
    public var documentBlock: String?
    /// Pictures for the model, sent with the LAST user turn, in order. Providers whose model can't see images
    /// drop them (the app checks `ProviderSetup.supportsImages` first and falls back to text). Never sent in history.
    public var images: [ImageAttachment]
    /// `.off`: answer straight away, no reasoning first (Translate, bilingual, short Explain on local models).
    /// Providers that can't switch thinking off ignore it.
    public var thinking: ThinkingMode = .auto
    /// Longest wait for the FIRST answer text (thinking time counts). Past it the provider stops the stream and
    /// throws `ReaderError.tooSlow`. Once answer text is flowing, it is never cut. `nil` = no limit.
    public var answerDeadline: Duration? = nil

    /// Local models: how long to wait for the first answer text (owner decision 2026-12-10).
    public static let localAnswerDeadline: Duration = .seconds(90)
    /// Translate / bilingual / short Explain with thinking off: room for the answer only.
    public static let shortAnswerMaxTokens = 1_536

    /// Online models that don't think keep the old limit.
    public static let defaultMaxTokens = 2_048
    /// Local providers, and any model known to think, get this room (reasoning counts against the limit).
    public static let thinkingMaxTokens = 8_192
    public static let maxTokensCeiling = 32_768

    /// The limit to send: 8,192 for local providers or when the model thinks, else 2,048. Each retry
    /// (`attempt` 1, 2, ...) after `ReaderError.ranOutWhileThinking` doubles it, up to 32,768.
    public static func tokenLimit(isLocal: Bool, thinks: Bool, attempt: Int = 0) -> Int {
        let base = (isLocal || thinks) ? thinkingMaxTokens : defaultMaxTokens
        return min(maxTokensCeiling, base << max(0, min(attempt, 4)))
    }

    public init(system: String, turns: [ChatTurn], maxTokens: Int = ModelRequest.defaultMaxTokens, kind: RequestKind,
                question: String, quote: String?, documentBlock: String? = nil, images: [ImageAttachment] = []) {
        self.system = system
        self.turns = turns
        self.maxTokens = maxTokens
        self.kind = kind
        self.question = question
        self.quote = quote
        self.documentBlock = documentBlock
        self.images = images
    }

    /// `documentBlock` then `system`, as one string (OpenAI-style providers).
    public var combinedSystem: String {
        guard let documentBlock, !documentBlock.isEmpty else { return system }
        return documentBlock + "\n\n" + system
    }
}
