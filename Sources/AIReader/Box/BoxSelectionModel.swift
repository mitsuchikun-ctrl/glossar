import AppKit
import CoreGraphics
import Observation
import PDFKit
import ReaderCore
import SwiftUI

/// A box on a page: 0-based page, rect in PDF page space (points, origin bottom-left).
struct BoxSelection: Equatable {
    var pageIndex: Int
    var rect: CGRect
}

/// Box and ask state of one tab: drawing the box (⌥-drag or the armed toolbar button), the ask card, the faint
/// outline kept after a question, and the flash when a chat thumbnail is clicked.
@Observable
final class BoxSelectionModel {
    @ObservationIgnored weak var reader: ReaderModel? {
        didSet {
            // A new question (not a box question) ends the faint outline of the last box.
            reader?.session.onQuestionAsked = { [weak self] in self?.faint = nil }
        }
    }
    /// The toolbar button / menu item armed box drawing: the next plain drag on the page draws a box.
    private(set) var isArmed = false
    /// The box on screen (with its ask card), if any.
    var current: BoxSelection?
    /// The box being dragged.
    private(set) var drawing: BoxSelection?
    /// The box of the last question: stays as a faint outline until the next question.
    private(set) var faint: BoxSelection?
    private(set) var flashing: BoxSelection?
    private(set) var flashOpacity = 1.0
    /// Bumped when the page moves (scroll, zoom, resize), so the overlay recomputes view rects.
    private(set) var tick = 0
    /// The ask card's text field.
    var draft = ""
    /// The tiny picture of the box on the ask card (drawn off the main thread right after the box is drawn).
    private(set) var cardThumbnail: NSImage?

    @ObservationIgnored private weak var pdfView: PDFView?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var dragPage: PDFPage?
    @ObservationIgnored private var dragStart = CGPoint.zero
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// The ask card's field has keyboard focus (set by the card); Esc then belongs to the box.
    @ObservationIgnored var cardFocused = false
    /// One render copy of the PDF, off the main thread, created on the first send.
    @ObservationIgnored private var renderer: BoxRenderer?
    @ObservationIgnored private var unlockPassword: String?
    @ObservationIgnored private static var demoDone = false

    /// Toolbar "box" button / AI menu "Box and Ask". (⌥-drag works without arming.)
    /// A second click on the toolbar button (or menu item) while armed turns it off again.
    func begin() {
        if isArmed { cancel() } else {
            isArmed = true
            pdfView?.window?.acceptsMouseMovedEvents = true
        }
    }

    /// The user unlocked a password-protected PDF: the off-main render copy needs the password too.
    /// (ReaderModel.unlock should call this with the accepted password.)
    func documentUnlocked(password: String) {
        unlockPassword = password
        if let renderer { Task { await renderer.setPassword(password) } }
    }

    /// Esc, sending, or leaving the page: the box and its card go away.
    func cancel() {
        isArmed = false
        cardFocused = false
        current = nil
        cardThumbnail = nil
        drawing = nil
        dragPage = nil
        draft = ""
    }

    /// A box was drawn: the ask card opens beside it, with a small picture of what is inside.
    private func showCard(for box: BoxSelection) {
        current = box
        cardThumbnail = nil
        HelperModel.shared.notify(.boxDrawn)
        guard let reader, let doc = reader.pdf else { return }
        let renderer = renderer(for: doc, reader: reader)
        Task { [weak self] in
            let data = await renderer.thumbnail(pageIndex: box.pageIndex, rect: box.rect)
            guard let self, self.current == box, let data else { return }
            self.cardThumbnail = NSImage(data: data)
        }
    }

    private func renderer(for doc: PDFDocument, reader: ReaderModel) -> BoxRenderer {
        if let renderer { return renderer }
        let made = BoxRenderer(data: reader.bilingual.fileData, url: doc.documentURL, password: unlockPassword)
        renderer = made
        return made
    }

    /// The chat thumbnail was clicked: briefly outline this area again (ReaderModel.revealArea has scrolled there).
    func flash(pageIndex: Int, rect: CGRect) {
        flashTask?.cancel()
        flashing = BoxSelection(pageIndex: pageIndex, rect: rect)
        flashOpacity = 1
        let reduce = Motion.reduce
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.tick += 1
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            if reduce { self.flashOpacity = 0 } else { withAnimation(.easeOut(duration: 0.5)) { self.flashOpacity = 0 } }
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            self.flashing = nil
        }
    }

    // MARK: Geometry

    /// A page-space rect in the overlay's coordinates (top-left origin).
    func viewRect(_ box: BoxSelection) -> CGRect? {
        _ = tick
        guard let pdfView, let page = pdfView.document?.page(at: box.pageIndex) else { return nil }
        var r = pdfView.convert(box.rect, from: page)
        if !pdfView.isFlipped { r.origin.y = pdfView.bounds.height - r.maxY }
        return r
    }

    // MARK: Attach (called by PDFKitView)

    func attach(to view: PDFView) {
        pdfView = view
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        let center = NotificationCenter.default
        let bump: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.tick += 1 }
        }
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewVisiblePagesChanged, .PDFViewPageChanged] {
            observers.append(center.addObserver(forName: name, object: view, queue: .main, using: bump))
        }
        view.postsFrameChangedNotifications = true
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main, using: bump))
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let clip = view?.documentView?.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            self.observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: bump))
        }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved, .keyDown]) { [weak self] event in
                nonisolated(unsafe) let e = event // the monitor runs on the main thread
                let consumed = MainActor.assumeIsolated { self?.handle(e) ?? false }
                return consumed ? nil : event
            }
        }
        openDemoBox()
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    /// `--demo-box=<page>,<x>,<y>,<w>,<h>` (1-based page, PDF points): open with that box and its ask card.
    private func openDemoBox() {
        guard LaunchOptions.isDemo, !Self.demoDone, let raw = LaunchOptions.demoBox else { return }
        let n = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 5, n[0] >= 1, n[3] > 0, n[4] > 0 else { return }
        Self.demoDone = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, let reader = self.reader, reader.loadState == .ready else { return }
            let index = Int(n[0]) - 1
            guard let page = reader.pdf?.page(at: index) else { return }
            let rect = CGRect(x: n[1], y: n[2], width: n[3], height: n[4])
            self.pdfView?.go(to: rect, on: page)
            try? await Task.sleep(for: .milliseconds(250))
            self.tick += 1
            self.showCard(for: BoxSelection(pageIndex: index, rect: rect))
        }
    }

    // MARK: Events

    /// True when the event was used (it is swallowed).
    private func handle(_ event: NSEvent) -> Bool {
        guard let pdfView, event.window != nil, event.window === pdfView.window else { return false }
        switch event.type {
        case .keyDown:
            guard event.keyCode == 53, isArmed || current != nil || drawing != nil else { return false }
            let responder = pdfView.window?.firstResponder
            if (responder as? NSTextView)?.hasMarkedText() == true { return false }
            // Esc in the composer (or the search field) is not ours: it still stops a stream.
            let view = responder as? NSView
            let inside = view?.isDescendant(of: pdfView) == true || cardFocused || !(responder is NSTextView)
            guard inside else { return false }
            cancel()
            return true
        case .mouseMoved:
            if isArmed || drawing != nil { updateCursor(event, in: pdfView) }
            return false
        case .leftMouseDown:
            guard reader?.viewMode == .original else { return false }
            let p = pdfView.convert(event.locationInWindow, from: nil)
            guard pdfView.bounds.contains(p),
                  let hit = pdfView.window?.contentView?.superview?.hitTest(event.locationInWindow), hit.isDescendant(of: pdfView) else { return false }
            guard isArmed || event.modifierFlags.contains(.option) else {
                if current != nil { cancel() } // a plain click on the page dismisses the card
                return false
            }
            guard let page = pdfView.page(for: p, nearest: false) else { return false }
            faint = nil
            current = nil
            draft = ""
            dragPage = page
            dragStart = Self.clamped(pdfView.convert(p, to: page), in: page)
            drawing = nil
            return true
        case .leftMouseDragged:
            guard let page = dragPage, let doc = pdfView.document else { return false }
            updateCursor(event, in: pdfView)
            let p = pdfView.convert(event.locationInWindow, from: nil)
            let q = Self.clamped(pdfView.convert(p, to: page), in: page)
            let rect = CGRect(x: min(dragStart.x, q.x), y: min(dragStart.y, q.y), width: abs(q.x - dragStart.x), height: abs(q.y - dragStart.y))
            drawing = BoxSelection(pageIndex: doc.index(for: page), rect: rect)
            return true
        case .leftMouseUp:
            guard dragPage != nil else { return false }
            dragPage = nil
            let box = drawing
            drawing = nil
            if let box, box.rect.width >= 8, box.rect.height >= 8 {
                isArmed = false
                showCard(for: box)
            }
            return true
        default:
            return false
        }
    }

    /// Crosshair over the page while armed. PDFKit resets the cursor after the event, so set it a beat later.
    private func updateCursor(_ event: NSEvent, in view: PDFView) {
        guard view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return }
        DispatchQueue.main.async { NSCursor.crosshair.set() }
    }

    private static func clamped(_ p: CGPoint, in page: PDFPage) -> CGPoint {
        let b = page.bounds(for: .cropBox)
        return CGPoint(x: min(max(p.x, b.minX), b.maxX), y: min(max(p.y, b.minY), b.maxY))
    }

    // MARK: Sending

    /// The card's send arrow or Return: the box becomes a quote with a picture, and the question goes to the sidebar.
    func send(_ kind: RequestKind, question: String) {
        guard let reader, let sel = current, let doc = reader.pdf, let page = doc.page(at: sel.pageIndex) else { return }
        if kind == .ask, question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        let crop = page.bounds(for: .cropBox)
        let inner = page.selection(for: sel.rect)?.string ?? ""
        let band = sel.rect.insetBy(dx: -crop.width, dy: -AreaCaption.reach).intersection(crop)
        let lines = page.selection(for: band)?.selectionsByLine().map {
            CaptionLine(text: $0.string ?? "", bounds: $0.bounds(for: page))
        } ?? []
        let caption = AreaCaption.nearest(lines: lines, box: sel.rect)
        let wantsImage = SettingsStore.shared.isConfigured
        let renderer = renderer(for: doc, reader: reader)
        // Sending must show the answer: open the sidebar if it is hidden.
        if !reader.sidebarOpen { withAnimation(Motion.reduce ? nil : Motion.panel) { reader.sidebarOpen = true } }
        // The card closes; the outline stays, faint, until the next question.
        faint = sel
        cancel()
        let session = reader.session
        Task {
            // The picture is drawn off the main thread, on the renderer's own copy of the PDF (C7).
            let rendered = wantsImage ? await renderer.render(pageIndex: sel.pageIndex, rect: sel.rect) : nil
            let quote = QuoteRef(area: sel.rect, pageIndex: sel.pageIndex, thumbnail: rendered?.thumbnail ?? Data(), innerText: inner)
            session.sendArea(kind, question: question, quote: quote, image: rendered?.image, caption: caption)
        }
    }
}

/// A private copy of the PDF for drawing box pictures, off the main thread (like ParagraphIndex). Created lazily
/// on the first render; a password-protected file is unlocked with the password the user typed.
actor BoxRenderer {
    private let data: Data?
    private let url: URL?
    private var password: String?
    private var document: PDFDocument?
    private var loaded = false

    init(data: Data?, url: URL?, password: String?) {
        self.data = data
        self.url = url
        self.password = password
    }

    func setPassword(_ password: String) {
        self.password = password
        if let document, document.isLocked { _ = document.unlock(withPassword: password) }
    }

    /// Just the small picture of the box (for the ask card), without the big page picture a question needs.
    func thumbnail(pageIndex: Int, rect: CGRect) -> Data? {
        guard let page = page(pageIndex) else { return nil }
        return BoxRender.thumbnail(page: page, rect: rect)
    }

    func render(pageIndex: Int, rect: CGRect) -> BoxRender? {
        guard let page = page(pageIndex) else { return nil }
        return BoxRender.make(page: page, pageIndex: pageIndex, rect: rect)
    }

    private func page(_ pageIndex: Int) -> PDFPage? {
        if !loaded {
            loaded = true
            let bytes = data ?? url.flatMap { try? Data(contentsOf: $0) }
            document = bytes.flatMap { PDFDocument(data: $0) }
        }
        guard let document else { return nil }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else { return nil }
        }
        return document.page(at: pageIndex)
    }
}

// MARK: Rendering (off the main thread, on a separate PDFDocument copy)

struct BoxRender: Sendable {
    var thumbnail: Data
    var image: ImageAttachment

    /// The page area around the box at 2x with the box outlined (long side at most 1568 px), and a thumbnail of the box alone.
    nonisolated static func make(page: PDFPage, pageIndex: Int, rect: CGRect) -> BoxRender? {
        let crop = page.bounds(for: .cropBox)
        let margin = max(80, 0.75 * max(rect.width, rect.height))
        let region = rect.insetBy(dx: -margin, dy: -margin).intersection(crop)
        // Shrink until the PNG is small enough for every provider (about 3.75 MB).
        guard let big = AreaImageFit.fit(startSide: ImageAttachment.maxLongSide, render: { png(page, region: region, maxSide: CGFloat($0), outline: rect) }),
              let small = png(page, region: rect.intersection(crop), maxSide: CGFloat(QuoteRef.areaThumbnailSide), outline: nil) else { return nil }
        let image = ImageAttachment(
            png: big.png,
            description: "Page \(pageIndex + 1) of the document, cropped around the area the user boxed. The box is drawn as a red rectangle.",
            pixelWidth: big.width, pixelHeight: big.height)
        return BoxRender(thumbnail: small.png, image: image)
    }

    /// The box alone, small.
    nonisolated static func thumbnail(page: PDFPage, rect: CGRect) -> Data? {
        let crop = page.bounds(for: .cropBox)
        return png(page, region: rect.intersection(crop), maxSide: CGFloat(QuoteRef.areaThumbnailSide), outline: nil)?.png
    }

    private nonisolated static func png(_ page: PDFPage, region: CGRect, maxSide: CGFloat, outline: CGRect?) -> (png: Data, width: Int, height: Int)? {
        guard region.width > 0, region.height > 0 else { return nil }
        let scale = min(2, maxSide / max(region.width, region.height))
        let w = max(1, Int((region.width * scale).rounded(.up))), h = max(1, Int((region.height * scale).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        page.draw(with: .cropBox, to: ctx)
        if let outline {
            ctx.setStrokeColor(CGColor(red: 0.93, green: 0.13, blue: 0.13, alpha: 1))
            ctx.setLineWidth(2.5 / scale)
            ctx.stroke(outline)
        }
        guard let cg = ctx.makeImage(), let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return nil }
        return (data, w, h)
    }
}

// MARK: Overlay

/// Drawn over the PDF view (ReaderWindow places it): box outlines and the ask card.
struct BoxAskOverlay: View {
    let model: ReaderModel

    var body: some View {
        let box = model.box
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let d = box.drawing, let r = box.viewRect(d) { BoxOutline(rect: r) }
                if let f = box.faint, box.current == nil, let r = box.viewRect(f) { BoxOutline(rect: r).opacity(0.3) }
                if let f = box.flashing, let r = box.viewRect(f) { BoxOutline(rect: r).opacity(box.flashOpacity) }
                if let c = box.current, let r = box.viewRect(c) {
                    BoxOutline(rect: r)
                    BoxAskCard(box: box, selection: c)
                        .offset(BoxAskCard.origin(for: r, in: geo.size))
                        .transition(.opacity)
                }
                if box.isArmed && box.drawing == nil && box.current == nil {
                    Text(L10n.tr("Drag on the page to draw a box. Esc cancels."))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .frame(width: geo.size.width)
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .animation(Motion.reduce ? nil : Motion.quick, value: model.box.current)
    }
}

private struct BoxOutline: View {
    let rect: CGRect
    var body: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(0.08))
            .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The ask card beside a drawn box, like the quote card in Claude Code's page preview: the quote on top (a tiny picture
/// of the box, "Box · Page N", ✕), one line to ask below, and a send arrow. It never covers the box and flips near edges.
private struct BoxAskCard: View {
    @Bindable var box: BoxSelectionModel
    let selection: BoxSelection
    @FocusState private var focused: Bool
    private var settings: SettingsStore { SettingsStore.shared }

    static let size = CGSize(width: 280, height: 82)
    private static let gap: CGFloat = 10
    private static let edge: CGFloat = 8

    /// Right of the box, else left, else below, else above; kept inside the view.
    static func origin(for r: CGRect, in view: CGSize) -> CGSize {
        let s = size
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, edge), max(edge, view.width - s.width - edge)) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, edge), max(edge, view.height - s.height - edge)) }
        if r.maxX + gap + s.width <= view.width - edge { return CGSize(width: r.maxX + gap, height: clampY(r.minY)) }
        if r.minX - gap - s.width >= edge { return CGSize(width: r.minX - gap - s.width, height: clampY(r.minY)) }
        if r.maxY + gap + s.height <= view.height - edge { return CGSize(width: clampX(r.minX), height: r.maxY + gap) }
        if r.minY - gap - s.height >= edge { return CGSize(width: clampX(r.minX), height: r.minY - gap - s.height) }
        return CGSize(width: clampX(r.minX), height: clampY(r.maxY - s.height - gap)) // box fills the view: sit inside its bottom
    }

    private var trimmed: String { box.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !trimmed.isEmpty && settings.isConfigured }

    var body: some View {
        let label = L10n.tr("Box \u{00B7} Page %d", selection.pageIndex + 1)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Group {
                    if let image = box.cardThumbnail {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "rectangle.dashed").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.12)))
                .accessibilityHidden(true)
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { box.cancel() } label: { Image(systemName: "xmark").fontWeight(.semibold) }
                    .buttonStyle(.quietIcon)
                    .help(L10n.tr("Close"))
                    .accessibilityLabel(L10n.tr("Close"))
            }
            .accessibilityElement(children: .contain)
            HStack(spacing: 6) {
                TextField(settings.isConfigured ? L10n.tr("Ask about this\u{2026}") : L10n.tr("Choose a model in Settings first"), text: $box.draft)
                    .textFieldStyle(.plain)
                    .disabled(!settings.isConfigured)
                    .focused($focused)
                    .onChange(of: focused) { _, now in box.cardFocused = now }
                    .onSubmit {
                        // Return that commits an IME candidate never gets here; the guard keeps it that way.
                        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return }
                        submit()
                    }
                    .accessibilityLabel(L10n.tr("Ask a question"))
                Button { submit() } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .disabled(!canSend)
                    .help(L10n.tr("Send (Return)"))
                    .accessibilityLabel(L10n.tr("Send"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.quaternary))
        }
        .padding(10)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.10), radius: 5, y: 1)
        .helperAnchor(.boxAskCard)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func submit() {
        guard canSend else { return }
        box.send(.ask, question: box.draft)
    }
}
