import AppKit
import ReaderCore
import SwiftUI

// SHARED SIGNATURES (Stage 6 Step 0), implementation: Worker 2.

/// Apple's Share button under a finished answer.
struct ShareAnswerButton: View {
    let message: ChatMessage
    @Environment(\.readerModel) private var model

    var body: some View {
        ShareIconButton(help: L10n.tr("Share")) { ShareContent.answer(message, model: model) }
    }
}

/// Share button in the notes panel (Worker 1 places it).
struct ShareNotesButton: View {
    let model: ReaderModel

    var body: some View {
        ShareIconButton(help: L10n.tr("Share Notes")) { ShareContent.notesPayload(model) }
            .disabled(ShareContent.notes(model).isEmpty)
    }
}

/// File → Share…
enum ShareCommands {
    /// First a small sheet to choose what to include, then the share picker.
    @MainActor static func shareDocument(_ model: ReaderModel) {
        guard let window = model.window else { return }
        let counts = ShareContent.counts(model)
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        let view = ShareDocumentSheet(counts: counts) { options in
            window.endSheet(sheet)
            DispatchQueue.main.async { sheet.contentViewController = nil } // breaks sheet → view → closure → sheet
            guard let options, let anchor = window.contentView else { return }
            let payload = ShareContent.documentPayload(model, options: options)
            // Below the top edge of the window, in the middle (a menu command has no button to point at).
            let b = anchor.bounds
            let rect = NSRect(x: b.midX - 1, y: anchor.isFlipped ? b.minY : b.maxY - 1, width: 2, height: 1)
            DispatchQueue.main.async {
                SharePresenter.show(payload, from: anchor, rect: rect, edge: anchor.isFlipped ? .maxY : .minY)
            }
        }
        sheet.contentViewController = NSHostingController(rootView: view)
        window.beginSheet(sheet)
    }
}

/// The small square.and.arrow.up button: opens the picker anchored to itself; a check shows briefly after
/// Glossar's own Copy items (saves show "Saved to …" instead).
private struct ShareIconButton: View {
    let help: String
    let payload: () -> SharePayload
    @State private var anchor = ShareAnchor()
    @State private var confirmed = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            guard let view = anchor.view else { return }
            // Saves get their own "Saved to …" line from the presenter; copies get the brief check.
            SharePresenter.show(payload(), from: view) { outcome in
                if case .copied = outcome { confirm() }
            }
        } label: {
            Image(systemName: confirmed ? "checkmark" : "square.and.arrow.up")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.quietIcon)
        .background(ShareAnchorView(anchor: anchor))
        .help(help)
        .accessibilityLabel(help)
    }

    private func confirm() {
        withAnimation(Motion.reduce ? nil : .easeOut(duration: 0.2)) { confirmed = true }
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.reduce ? nil : .easeOut(duration: 0.2)) { confirmed = false }
        }
    }
}

/// The NSView the picker points at.
private final class ShareAnchor {
    weak var view: NSView?
}

private struct ShareAnchorView: NSViewRepresentable {
    let anchor: ShareAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

/// File → Share…: what to include. Parts with nothing in them are shown but off.
private struct ShareDocumentSheet: View {
    let counts: ShareContent.Counts
    let finish: (ShareOptions?) -> Void
    @State private var options: ShareOptions

    init(counts: ShareContent.Counts, finish: @escaping (ShareOptions?) -> Void) {
        self.counts = counts
        self.finish = finish
        _options = State(initialValue: ShareOptions(notes: counts.notes > 0, quotes: counts.quotes > 0,
                                                    chat: counts.chat > 0, vocabulary: false))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Share This Document")).font(.headline)
            if counts.isEmpty {
                Text(L10n.tr("Nothing to share yet. Ask about the document or save notes first."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                row(L10n.tr("Notes"), count: counts.notes, isOn: $options.notes)
                row(L10n.tr("Highlights"), count: counts.quotes, isOn: $options.quotes)
                row(L10n.tr("Chat"), count: counts.chat, isOn: $options.chat)
                row(L10n.tr("Vocabulary"), count: counts.vocabulary, isOn: $options.vocabulary)
            }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Share\u{2026}")) { finish(options) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasContent)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 320)
    }

    private var hasContent: Bool {
        (options.notes && counts.notes > 0) || (options.quotes && counts.quotes > 0)
            || (options.chat && counts.chat > 0) || (options.vocabulary && counts.vocabulary > 0)
    }

    private func row(_ title: String, count: Int, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                Text(title)
                if count > 0 { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(count == 0)
    }
}
