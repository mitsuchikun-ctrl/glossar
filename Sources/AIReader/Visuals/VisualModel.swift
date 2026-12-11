import AppKit
import ReaderCore

/// What a picture block turned into after parsing its text. Parsed once per source and cached,
/// because the answer view re-renders on every streamed token.
enum VisualModel {
    case chart(ChartSpec)
    case diagram(DiagramLayout)
    case svg(NSImage)
    /// The text could not be drawn: the view shows it as code with a short note.
    case failed

    static func make(kind: VisualKind, source: String) -> VisualModel {
        let key = kind.rawValue + "\u{0}" + source
        if let cached = cache[key] { return cached }
        let model: VisualModel
        switch kind {
        case .chart:
            model = ChartSpec.decode(source).map { .chart($0) } ?? .failed
        case .mermaid:
            model = MermaidGraph.parse(source).map { .diagram(DiagramLayout.make(graph: $0)) } ?? .failed
        case .svg:
            if let clean = SVGSanitizer.sanitize(source), let image = NSImage(data: Data(clean.utf8)),
               image.size.width > 0, image.size.height > 0 {
                if let size = SVGSanitizer.intrinsicSize(clean) { image.size = NSSize(width: size.width, height: size.height) }
                model = .svg(image)
            } else {
                model = .failed
            }
        }
        if cache.count > 48 { cache.removeAll() }
        cache[key] = model
        return model
    }

    private static var cache: [String: VisualModel] = [:]

    /// The size the picture is designed at; the view scales it down to the sidebar width.
    var naturalSize: CGSize {
        switch self {
        case .chart(let spec): CGSize(width: 480, height: spec.kind == .pie ? 300 : 280)
        case .diagram(let layout): layout.size
        case .svg(let image): image.size
        case .failed: .zero
        }
    }

    /// Spoken summary of the content: chart values, or the diagram's node labels in order.
    var accessibilityValue: String {
        switch self {
        case .chart(let spec):
            let unit = spec.unit == "%" ? "%" : (spec.unit.map { " " + $0 } ?? "")
            let multi = spec.drawnSeries.count > 1
            return spec.drawnSeries.flatMap { s in
                s.points.map { (multi && !s.name.isEmpty ? s.name + " " : "") + $0.x + " " + ChartSpec.formatNumber($0.y) + unit }
            }.joined(separator: ", ")
        case .diagram(let layout): return layout.boxes.map(\.label).joined(separator: " → ")
        default: return ""
        }
    }

    /// Default file name for Save as PNG.
    var exportName: String {
        switch self {
        case .chart(let spec): spec.title ?? L10n.tr("Chart")
        case .diagram: L10n.tr("Diagram")
        default: L10n.tr("Picture")
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .chart(let spec): L10n.tr("Chart") + (spec.title.map { ": " + $0 } ?? "")
        case .diagram: L10n.tr("Diagram")
        case .svg: L10n.tr("Picture")
        case .failed: ""
        }
    }
}
