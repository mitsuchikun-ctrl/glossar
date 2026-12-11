import AppKit
import ReaderCore
import SwiftUI

/// A read-only AppKit text view for a finished answer. SwiftUI `Text` cannot report what is selected; this can,
/// so selecting words in an answer can become the quote in the input (like selecting in the PDF).
struct SelectableText: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    let lineSpacing: CGFloat
    var onQuote: ((Int) -> Void)?
    var onSelect: (String) -> Void
    @Environment(\.answerTypeAhead) private var typeAhead

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AnswerTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager() // TextKit 1: NSTextTable needs it
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = AnswerTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: AnswerTextView, context: Context) {
        let c = context.coordinator
        c.onQuote = onQuote
        c.onSelect = onSelect
        view.onTypeAhead = typeAhead
        let key = Key(blocks: blocks, lineSpacing: lineSpacing)
        guard c.key != key else { return }
        c.key = key
        view.textStorage?.setAttributedString(AnswerTextBuilder.build(blocks, lineSpacing: lineSpacing))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AnswerTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        guard let layout = view.layoutManager, let container = view.textContainer else { return nil }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    struct Key: Equatable {
        let blocks: [MarkdownBlock]
        let lineSpacing: CGFloat
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var key: Key?
        var onQuote: ((Int) -> Void)?
        var onSelect: ((String) -> Void)?
        private var debounce: Task<Void, Never>?

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            debounce?.cancel()
            // Dragging fires many changes; quote once the selection settles. An empty selection (a click, or
            // another view taking over) never clears the quote.
            debounce = Task { [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let view else { return }
                let range = view.selectedRange()
                guard range.length > 0, NSMaxRange(range) <= view.string.utf16.count else { return }
                let text = (view.string as NSString).substring(with: range)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.onSelect?(text) }
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url, let index = QuoteLink.segmentIndex(from: url) {
                onQuote?(index)
                return true
            }
            return false // other links open as usual
        }
    }
}

private struct AnswerTypeAheadKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Sends typed characters to the input when an answer text view has focus (U2).
    var answerTypeAhead: (@MainActor (String) -> Void)? {
        get { self[AnswerTypeAheadKey.self] }
        set { self[AnswerTypeAheadKey.self] = newValue }
    }
}

/// Drops its selection when another view takes focus, so only one answer shows a selection at a time.
final class AnswerTextView: NSTextView {
    var onTypeAhead: (@MainActor (String) -> Void)?

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { setSelectedRange(NSRange(location: 0, length: 0)) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option, .function]
        if let onTypeAhead, event.modifierFlags.isDisjoint(with: blocked),
           let chars = event.characters, !chars.isEmpty, chars != " ", chars != "\t",
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
            MainActor.assumeIsolated { onTypeAhead(chars) }
            return
        }
        super.keyDown(with: event)
    }

    /// Copying never carries the app's internal quote links.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard selectedRange().length > 0 else { return super.writeSelection(to: pboard, types: types) }
        pboard.declareTypes(types, owner: nil)
        var wrote = false
        for type in types where writeSelection(to: pboard, type: type) { wrote = true }
        return wrote
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard selectedRange().length > 0, let storage = textStorage else {
            return super.writeSelection(to: pboard, type: type)
        }
        let plain = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selectedRange()))
        plain.removeAttribute(.link, range: NSRange(location: 0, length: plain.length))
        switch type {
        case .string:
            pboard.setString(plain.string, forType: .string)
            return true
        case .rtf:
            guard let data = plain.rtf(from: NSRange(location: 0, length: plain.length)) else { return false }
            pboard.setData(data, forType: .rtf)
            return true
        default:
            return super.writeSelection(to: pboard, type: type)
        }
    }
}
