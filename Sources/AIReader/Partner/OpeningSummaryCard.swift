import ReaderCore
import SwiftUI

/// U11: optional opening help is a quiet "Summarize this document" link under the empty-chat line, never a card.
/// It asks the same summary (3 lines and key terms) the old card's button asked, in the chat.
/// Hidden until the document is ready and a model is chosen.
struct SummarizeLink: View {
    let model: ReaderModel

    private var session: ChatSession { model.session }

    private var isVisible: Bool {
        session.messages.isEmpty && !session.isPreparing && model.loadState == .ready
            && SettingsStore.shared.isConfigured && model.hasTextLayer
    }

    var body: some View {
        if isVisible {
            Button(L10n.tr("Summarize this document")) { session.askDocumentSummary() }
                .quietAction()
                .helperAnchor(.summarizeButton)
                .transition(.opacity)
        }
    }
}
