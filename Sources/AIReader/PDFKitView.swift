import AppKit
import PDFKit
import SwiftUI

/// PDFView that reports the first time it is on screen (launch-time probe).
final class ProbePDFView: PDFView, NSViewToolTipOwner {
    /// Marks the temporary AI highlight annotations (never saved; see ReaderModel).
    static let aiHighlightMarker = "AIReader.temporaryHighlight"
    /// Marks the saved-note highlights (drawn from the notes each launch; never saved into the file).
    static let savedHighlightMarker = "Glossar.savedHighlight"

    /// Set by the representable; the session receives type-ahead and Esc.
    weak var session: ChatSession?
    /// Looks up the tooltip of an AI highlight (kept out of the annotations so no comment icon is drawn).
    weak var model: ReaderModel?

    /// Hovering an AI highlight shows the start of the answer it came from.
    /// Registered on PDFKit's inner document view: it sits over this view and swallows the hover, so a
    /// tooltip rect on the PDFView itself never shows.
    private weak var tipHost: NSView?
    private var tipTag: NSView.ToolTipTag?

    /// D6: the sidebar opening or closing (or a window resize) re-fits the page width. The top-left point of the
    /// visible area is remembered before the change and put back once PDFKit has laid the pages out at the new width
    /// (in `layout()`, not a main-actor turn later). During a live resize the first anchor is kept and used by every pass,
    /// so the line being read does not drift. A scroll, key press or click by the user, or a different document, drops it.
    private var pendingAnchor: (page: PDFPage, point: CGPoint)?
    private var isRestoring = false

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanges = abs(newSize.width - frame.width) > 0.5
        if widthChanges, pendingAnchor == nil, document != nil, window != nil, frame.width > 0,
           let anchor = currentDestination, let page = anchor.page {
            pendingAnchor = (page, anchor.point)
        }
        super.setFrameSize(newSize)
        if pendingAnchor != nil { needsLayout = true }
    }

    /// Shows another document. Use this instead of overriding `document`: PDFKit reads that property on its own
    /// background queue (automatic form detection), and a main-actor override crashes there (v0.4 crash, 2026-12-22).
    func show(_ new: PDFDocument?) {
        guard new !== document else { return }
        pendingAnchor = nil
        document = new
    }

    override func scrollWheel(with event: NSEvent) { pendingAnchor = nil; super.scrollWheel(with: event) }
    override func mouseDown(with event: NSEvent) { pendingAnchor = nil; super.mouseDown(with: event) }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        restorePosition()
        pendingAnchor = nil
    }

    private func restorePosition() {
        guard let anchor = pendingAnchor, !isRestoring, anchor.page.document === document else { return }
        isRestoring = true
        go(to: PDFDestination(page: anchor.page, at: anchor.point))
        isRestoring = false
    }

    override func layout() {
        super.layout()
        if pendingAnchor != nil {
            restorePosition()
            if !inLiveResize { pendingAnchor = nil }
        }
        if let tipHost, let tipTag { tipHost.removeToolTip(tipTag) }
        let host = documentView ?? self
        tipHost = host
        tipTag = host.addToolTip(host.bounds, owner: self, userData: nil)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let p = convert(point, from: view)
        guard let page = page(for: p, nearest: false) else { return "" }
        let local = convert(p, to: page)
        let hit = page.annotations.first { $0.userName == Self.aiHighlightMarker && $0.bounds.contains(local) }
        return hit.flatMap { model?.aiTip(for: $0) } ?? ""
    }

    override func keyDown(with event: NSEvent) {
        pendingAnchor = nil
        guard let session else { return super.keyDown(with: event) }
        if event.keyCode == 53 { // Esc
            if session.canEscape { session.escape() } else { super.keyDown(with: event) }
            return
        }
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option, .function]
        if session.quote != nil, event.modifierFlags.isDisjoint(with: blocked),
           let chars = event.characters, !chars.isEmpty, chars != " ", chars != "\t",
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
            session.typeAhead = TypeAhead(text: chars)
            return
        }
        super.keyDown(with: event)
    }

    /// Right-click a page → "Read This Page Bilingual".
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let p = convert(event.locationInWindow, from: nil)
        guard model != nil, let document, let page = page(for: p, nearest: true) else { return menu }
        let pageIndex = document.index(for: page)
        // right-click an AI highlight → Keep turns it into a saved note.
        let local = convert(p, to: page)
        if let model, let hit = page.annotations.first(where: { $0.userName == Self.aiHighlightMarker && $0.bounds.contains(local) && model.canKeep($0) }) {
            let keep = NSMenuItem(title: L10n.tr("Keep Highlight"), action: #selector(keepHighlight(_:)), keyEquivalent: "")
            keep.target = self
            keep.representedObject = hit
            keep.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
            menu.insertItem(keep, at: 0)
            if menu.items.count > 1 { menu.insertItem(.separator(), at: 1) }
        }
        let item = NSMenuItem(title: L10n.tr("Read This Page Bilingual"), action: #selector(readPageBilingual(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = pageIndex
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item)
        return menu
    }

    @objc private func keepHighlight(_ sender: NSMenuItem) {
        guard let annotation = sender.representedObject as? PDFAnnotation else { return }
        model?.keepAIHighlight(annotation)
    }

    @objc private func readPageBilingual(_ sender: NSMenuItem) {
        guard let pageIndex = sender.representedObject as? Int else { return }
        model?.readPageBilingual(pageIndex)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { LaunchProbe.recordFirstFrame() }
    }
}

struct PDFKitView: NSViewRepresentable {
    let model: ReaderModel

    func makeNSView(context: Context) -> ProbePDFView {
        let view = ProbePDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        // Fit-to-width leaves a real 16 pt gutter of canvas either side (the default 4 pt reads as a thin sliver).
        view.pageBreakMargins = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        view.backgroundColor = .underPageBackgroundColor // Preview-like grey canvas
        view.pageShadowsEnabled = true
        view.show(model.pdf)
        view.session = model.session
        view.model = model
        model.pdfView = view
        model.pdfViewAttached()
        model.box.attach(to: view)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: ProbePDFView, context: Context) {
        view.show(model.pdf)
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    @MainActor
    final class Coordinator {
        private let model: ReaderModel
        private var debounce: Task<Void, Never>?
        private var observers: [any NSObjectProtocol] = []

        init(model: ReaderModel) { self.model = model }

        func attach(to view: PDFView) {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view else { return }
                    self.selectionChanged(in: view)
                }
            })
            observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view, let doc = view.document, let page = view.currentPage else { return }
                    self.model.pageChanged(doc.index(for: page))
                }
            })
        }

        /// ~200 ms debounce, and only once the mouse is up, so dragging never produces a quote per mouse move.
        private func selectionChanged(in view: PDFView) {
            debounce?.cancel()
            debounce = Task { [weak self, weak view] in
                try? await Task.sleep(for: .milliseconds(200))
                // Pausing mid-drag must not quote half a selection: wait for the mouse-up.
                while NSEvent.pressedMouseButtons & 1 != 0 {
                    try? await Task.sleep(for: .milliseconds(50))
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled, let self, let view, let doc = view.document,
                      let selection = view.currentSelection, let text = selection.string,
                      let page = selection.pages.first else { return }
                self.model.selectionChanged(text: text, pageIndex: doc.index(for: page))
            }
        }

        isolated deinit {
            for o in observers { NotificationCenter.default.removeObserver(o) }
        }
    }
}
