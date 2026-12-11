import Foundation

// SHARED, FROZEN (Stage 2 Step 0). Contract: specs/stage2-interfaces.md §1. Change only via the Code Lead.

/// One piece of a streamed answer.
public enum StreamEvent: Sendable, Equatable {
    /// Answer text (the raw answer, including quote markers and the memory block; see `AnswerMarkup`).
    case text(String)
    /// Reasoning from a thinking model (`reasoning_content`, Claude thinking deltas). Never shown as the
    /// answer and never sent back in history; the UI only shows "Thinking…" while these arrive.
    case thinking(String)
}

public protocol ModelProvider: Sendable {
    /// Streams the answer. Cancelling the consuming task cancels the request (C10).
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error>
    /// Model ids the server reports.
    func listModels() async throws -> [String]
}
