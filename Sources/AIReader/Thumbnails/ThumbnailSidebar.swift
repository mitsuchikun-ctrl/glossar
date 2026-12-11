import PDFKit
import ReaderCore
import SwiftUI

// SHARED SIGNATURE (Stage 4 Step 0), implementation: Worker 4.

/// Left sidebar with page thumbnails, like Preview: page numbers under each, the current page selected,
/// the list follows the document, click or ↑/↓ to go to a page, a small accent dot on pages with AI highlights.
struct ThumbnailSidebar: View {
    let model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 10) {
                    ForEach(0..<model.pageCount, id: \.self) { i in
                        ThumbnailCell(model: model, index: i,
                                      isCurrent: i == model.pageIndex,
                                      isMarked: model.aiMarkedPages.contains(i))
                            .id(i)
                            .onTapGesture {
                                focused = true
                                model.showPage(i)
                            }
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { step(-1) }
            .onKeyPress(.downArrow) { step(1) }
            .onKeyPress(.home) { jump(0) }
            .onKeyPress(.end) { jump(model.pageCount - 1) }
            .onAppear { proxy.scrollTo(model.pageIndex, anchor: .center) }
            .onChange(of: model.pageIndex) { _, page in
                // Follow the document: the smallest scroll that shows the current page.
                if Motion.reduce {
                    proxy.scrollTo(page)
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(page) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("Thumbnails"))
        }
        .background { SidebarMaterial().ignoresSafeArea() }
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        jump(model.pageIndex + delta)
    }

    private func jump(_ page: Int) -> KeyPress.Result {
        guard model.pageCount > 0 else { return .ignored }
        let target = min(max(page, 0), model.pageCount - 1)
        if target != model.pageIndex { model.showPage(target) }
        return .handled
    }
}

/// One page: the thumbnail (rendered lazily off the main thread) and its number.
private struct ThumbnailCell: View {
    let model: ReaderModel
    let index: Int
    let isCurrent: Bool
    let isMarked: Bool

    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale
    @Environment(\.controlActiveState) private var activeState

    private var aspect: CGFloat {
        model.pdf?.page(at: index).map(ThumbnailRenderer.aspect(of:)) ?? 0.77
    }

    var body: some View {
        let size = ThumbnailRenderer.fit(aspect: aspect)
        VStack(spacing: 5) {
            page(size: size)
                .padding(5)
                .background {
                    // Preview-style selection: a soft rounded backing behind the current page.
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isCurrent ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : .clear)
                }
            label
        }
        .contentShape(Rectangle())
        .task(id: index) {
            if let hit = model.thumbnails?.cached(index) { image = hit; return }
            image = await model.thumbnails?.image(index, aspect: aspect, scale: scale)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Page %d", index + 1))
        .accessibilityValue(isMarked ? L10n.tr("Has AI highlights") : "")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.showPage(index) }
    }

    private func page(size: CGSize) -> some View {
        ZStack {
            Color.white // pages are white in Light and Dark, as in Preview
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            Rectangle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
        }
        .animation(Motion.reduce ? nil : .easeOut(duration: 0.15), value: image != nil)
    }

    /// Page number; on the current page an accent capsule (grey when the window isn't active).
    private var label: some View {
        let selected = isCurrent
        let tint: Color = activeState == .inactive ? Color.secondary : Color.accentColor
        return HStack(spacing: 4) {
            Text(verbatim: "\(index + 1)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background {
                    Capsule().fill(selected ? tint : .clear)
                }
            if isMarked {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
            }
        }
        // Keep the number centred whether or not the dot is there.
        .padding(.leading, isMarked ? 9 : 0)
        .frame(height: 18)
    }
}

/// Preview's sidebar material behind the thumbnails (follows Light/Dark and the desktop tint).
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
