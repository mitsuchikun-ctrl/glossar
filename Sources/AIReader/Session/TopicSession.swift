import Foundation
import Observation
import ReaderCore

// OWNER: Worker C. Signatures below are the Step 0 contract (specs/stage2-interfaces.md §5); C may add
// members but not change these. Working baseline: C wires it to windows/tabs.

/// A tab that belongs to a topic session (C's ReaderModel conforms).
@MainActor
protocol TopicMember: AnyObject {
    var documentName: String { get }
    var textSource: (any QuoteTextSource)? { get }
    /// Bring this tab to the front, jump to the passage and flash it.
    func reveal(_ match: QuoteMatch)
    /// Bring this tab to the front and jump to a page (0-based), e.g. from a memory note.
    func revealPage(_ pageIndex: Int)
    /// Temporary AI highlights for the quotes of the latest answer (never saved, never written to the file).
    func showAIHighlights(_ items: [AIHighlight])
    func clearAIHighlights()
}

/// One verified quote to mark in a PDF, with the start of its answer as a tooltip.
struct AIHighlight {
    let match: QuoteMatch
    let tip: String
}

/// One per window tab group: shared memory + the documents of its tabs. Each tab keeps its own ChatSession.
/// Lifetime: held strongly by its tabs' models, so it (and its memory) is freed when the last tab closes.
@MainActor
@Observable
final class TopicSession: Identifiable {
    let id = UUID()
    let memory = SessionMemory()
    /// Window title: first file's name until renamed.
    var title: String
    /// Every document that joined, in order; kept after its tab closes so notes still name it.
    private(set) var documents: [SessionDocument] = []

    @ObservationIgnored private var members: [DocumentHandle: Weak] = [:]
    @ObservationIgnored private var nextNumber = 1

    private struct Weak { weak var member: (any TopicMember)? }

    init(title: String = "") {
        self.title = title
    }

    /// A tab joins (opened in, or dragged into, this group). Returns its handle for this session.
    func join(_ member: any TopicMember) -> DocumentHandle {
        let handle = DocumentHandle(nextNumber)
        nextNumber += 1
        documents.append(SessionDocument(handle: handle, name: member.documentName))
        members[handle] = Weak(member: member)
        if title.isEmpty { title = member.documentName }
        return handle
    }

    /// A tab left (closed or moved to another group). Memory is kept.
    func leave(_ handle: DocumentHandle) {
        members[handle] = nil
    }

    func document(_ handle: DocumentHandle) -> SessionDocument? {
        documents.first { $0.handle == handle }
    }

    /// Text of every open document, for `QuoteVerifier.verify`.
    func textSources() -> [DocumentHandle: any QuoteTextSource] {
        var out: [DocumentHandle: any QuoteTextSource] = [:]
        for (handle, box) in members {
            if let source = box.member?.textSource { out[handle] = source }
        }
        return out
    }

    /// Documents whose tab is still open (what the model may quote from).
    var openDocuments: [SessionDocument] {
        documents.filter { members[$0.handle]?.member != nil }
    }

    func isOpen(_ handle: DocumentHandle) -> Bool {
        members[handle]?.member != nil
    }

    /// The window title can arrive after the tab joined.
    func rename(_ handle: DocumentHandle, to name: String) {
        guard let i = documents.firstIndex(where: { $0.handle == handle }), documents[i].name != name else { return }
        documents[i].name = name
        if title.isEmpty || documents.count == 1 { title = name }
    }

    /// Memory note link: jump to a page of one document. False if that tab is closed.
    @discardableResult
    func revealPage(document: DocumentHandle, pageIndex: Int) -> Bool {
        guard let member = members[document]?.member else { return false }
        member.revealPage(pageIndex)
        return true
    }

    /// Mark the verified quotes of an answer in whichever tabs they belong to.
    func showHighlights(_ items: [AIHighlight]) {
        let byDocument = Dictionary(grouping: items, by: { $0.match.document })
        for (handle, group) in byDocument {
            members[handle]?.member?.showAIHighlights(group)
        }
    }

    /// Cleared on the next question.
    func clearHighlights() {
        for box in members.values { box.member?.clearAIHighlights() }
    }

    /// Quote link clicked. False if that document's tab is closed (the UI then shows the quote as plain text).
    @discardableResult
    func reveal(_ match: QuoteMatch) -> Bool {
        guard let member = members[match.document]?.member else { return false }
        member.reveal(match)
        return true
    }
}
