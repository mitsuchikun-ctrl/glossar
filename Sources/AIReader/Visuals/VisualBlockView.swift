import AppKit
import ReaderCore
import SwiftUI

// OWNER: Worker P (Pictures in answers). Signature is SHARED and frozen: `VisualBlockView(kind:source:)`.
// A fenced ```chart / ```mermaid / ```svg block from an answer, drawn natively and offline.
// An empty source means the block is still streaming: a quiet "Drawing…" instead of half a picture.
struct VisualBlockView: View {
    let kind: VisualKind
    let source: String

    @State private var enlarged = false
    @State private var hovering = false
    @State private var copied = false
    @State private var saveFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: VisualModel { VisualModel.make(kind: kind, source: source) }

    var body: some View {
        if source.isEmpty {
            Text(L10n.tr("Drawing…")).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if case .failed = model {
            failed
        } else {
            picture(model)
        }
    }

    private func picture(_ model: VisualModel) -> some View {
        VisualFigure(model: model, large: false)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(pictureBackground, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 2) {
                    iconButton("arrow.up.left.and.arrow.down.right", help: L10n.tr("Enlarge")) { enlarged = true }
                    iconButton(copied ? "checkmark" : "doc.on.doc", help: L10n.tr("Copy Image")) { copy(model) }
                    iconButton("square.and.arrow.down", help: L10n.tr("Save as PNG…")) { save(model) }
                }
                .padding(4)
                .background(.regularMaterial, in: Capsule())
                .padding(6)
                .opacity(hovering ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { enlarged = true }
            .contextMenu {
                Button(L10n.tr("Enlarge")) { enlarged = true }
                Button(L10n.tr("Copy Image")) { copy(model) }
                Button(L10n.tr("Save as PNG…")) { save(model) }
            }
            .sheet(isPresented: $enlarged) {
                EnlargedPicture(model: model, copy: { VisualExport.copy(model) }, save: { VisualExport.save(model, suggestedName: model.exportName) })
            }
            .alert(L10n.tr("Couldn't save the picture."), isPresented: Binding(get: { saveFailed && !enlarged }, set: { saveFailed = $0 })) {
                Button(L10n.tr("Done")) {}
            }
            .focusable()
            .onKeyPress(.space) { enlarged = true; return .handled }
            .onKeyPress(.return) { enlarged = true; return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.accessibilityTitle)
            .accessibilityValue(model.accessibilityValue)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { enlarged = true }
            .accessibilityAction(named: Text(L10n.tr("Copy Image"))) { copy(model) }
            .accessibilityAction(named: Text(L10n.tr("Save as PNG…"))) { save(model) }
    }

    private var pictureBackground: Color {
        // SVG drawings assume a light page; charts and flowcharts follow the system appearance.
        kind == .svg ? Color.white : Color(nsColor: .textBackgroundColor).opacity(0.6)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 22, height: 20) }
            .buttonStyle(.borderless).help(help).accessibilityLabel(help)
    }

    private var failed: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(failureNote).font(.caption).foregroundStyle(.secondary)
            Text(source).font(.callout.monospaced())
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var failureNote: String {
        switch kind {
        case .chart: L10n.tr("Can't draw this chart")
        case .mermaid: L10n.tr("Can't draw this diagram")
        case .svg: L10n.tr("Can't draw this picture")
        }
    }

    private func copy(_ model: VisualModel) {
        guard VisualExport.copy(model) else { return }
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.4)); copied = false }
    }

    private func save(_ model: VisualModel) {
        if !VisualExport.save(model, suggestedName: model.exportName) { saveFailed = true }
    }
}

/// The picture itself. Charts take the width they are given; flowcharts and SVG keep their aspect ratio.
struct VisualFigure: View {
    let model: VisualModel
    let large: Bool

    var body: some View {
        switch model {
        case .chart(let spec):
            ChartContent(spec: spec, large: large, showTitle: !large)
        case .diagram(let layout):
            Scaled(size: layout.size, maxScale: large ? 2 : 1, minScale: DiagramLayout.minScale) { DiagramContent(layout: layout) }
        case .svg(let image):
            Scaled(size: image.size, maxScale: large ? 3 : 2) {
                Image(nsImage: image).resizable().interpolation(.high)
            }
        case .failed:
            EmptyView()
        }
    }
}

/// Shows `content` (designed at `size`) scaled to the available width, keeping its aspect ratio.
/// Never below `minScale`: wider content scrolls sideways instead of becoming unreadable.
private struct Scaled<Content: View>: View {
    let size: CGSize
    let maxScale: CGFloat
    var minScale: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var available: CGFloat = 0
    @Environment(\.visualExporting) private var exporting

    private var scale: CGFloat {
        let w = available > 0 ? available : size.width
        return min(maxScale, max(minScale, w / size.width))
    }

    var body: some View {
        let s = scale
        let drawn = CGSize(width: size.width * s, height: size.height * s)
        let figure = content
            .frame(width: size.width, height: size.height)
            .scaleEffect(s, anchor: .topLeading)
            .frame(width: drawn.width, height: drawn.height, alignment: .topLeading)
        Group {
            if exporting {
                figure
            } else if available > 0, drawn.width > available + 0.5 {
                ScrollView(.horizontal, showsIndicators: true) { figure }.frame(height: drawn.height + 12)
            } else {
                figure
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
    }
}

private struct EnlargedPicture: View {
    let model: VisualModel
    let copy: () -> Bool
    let save: () -> Bool
    @State private var copied = false
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if case .chart(let spec) = model, let title = spec.title {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            ScrollView { VisualFigure(model: model, large: true).padding(4) }
            HStack {
                Button(copied ? L10n.tr("Copied") : L10n.tr("Copy Image"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                    guard copy() else { return }
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.4)); copied = false }
                }
                Button(L10n.tr("Save as PNG…")) { if !save() { saveFailed = true } }
                Spacer()
                Button(L10n.tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 720, minHeight: 440, idealHeight: 520)
        .onExitCommand { dismiss() }
        .alert(L10n.tr("Couldn't save the picture."), isPresented: $saveFailed) { Button(L10n.tr("Done")) {} }
    }
}
