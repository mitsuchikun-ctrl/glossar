import CoreGraphics
import Foundation
import ReaderCore

/// A laid-out flowchart: layers from `MermaidGraph.layers()`, boxes sized from their text, straight arrows.
struct DiagramLayout {
    struct Box: Identifiable {
        let id: String
        let label: String
        let shape: MermaidGraph.Shape
        let rect: CGRect
        /// Width the text may use inside the box.
        let textWidth: CGFloat
    }

    struct Arrow: Identifiable {
        let id: Int
        let from: CGPoint
        let to: CGPoint
        let label: String?
    }

    static let font: CGFloat = 12
    var boxes: [Box] = []
    var arrows: [Arrow] = []
    var size: CGSize = .zero

    /// Content width of an answer in the sidebar; a left-to-right chart wider than this / 0.8 is laid out top down instead.
    static let sidebarContentWidth: CGFloat = 290
    static let minScale: CGFloat = 0.8

    /// Lays out LR flowcharts left to right, unless that would need shrinking below 0.8x in the sidebar.
    static func make(graph: MermaidGraph) -> DiagramLayout {
        let lr = DiagramLayout(graph: graph)
        guard graph.direction == .leftToRight, lr.size.width * minScale > sidebarContentWidth else { return lr }
        var td = graph
        td.direction = .topDown
        return DiagramLayout(graph: td)
    }

    init(graph: MermaidGraph) {
        let margin: CGFloat = 10, gapCross: CGFloat = 16
        let leftToRight = graph.direction == .leftToRight
        // Room for the arrow labels between two layers (side by side when left to right, stacked when top down).
        let labelRoom = graph.edges.compactMap(\.label).map { leftToRight ? Self.textWidth($0) * 0.9 + 28 : 40 }.max() ?? 0
        let gapAlong = min(max(46, labelRoom), 120)
        let byID = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })

        // Box sizes.
        var sizes: [String: (size: CGSize, text: CGFloat)] = [:]
        for node in graph.nodes {
            let textW = Self.textWidth(node.label)
            let maxInner: CGFloat = 112
            let lines = max(1, Int((textW / maxInner).rounded(.up)))
            let w = min(textW, maxInner) + 34
            let h = CGFloat(lines) * (Self.font + 5) + 16
            switch node.shape {
            case .diamond: sizes[node.id] = (CGSize(width: max(w * 1.45, 84), height: max(h * 1.55, 54)), min(textW, maxInner))
            default: sizes[node.id] = (CGSize(width: max(w, 56), height: max(h, 34)), min(textW, maxInner))
            }
        }

        // Positions: one column (LR) or row (TD) per layer, boxes stacked across it and centred.
        let layers = graph.layers()
        func along(_ s: CGSize) -> CGFloat { leftToRight ? s.width : s.height }
        func cross(_ s: CGSize) -> CGFloat { leftToRight ? s.height : s.width }
        let crossTotals = layers.map { layer in
            layer.reduce(CGFloat(0)) { $0 + cross(sizes[$1]!.size) } + gapCross * CGFloat(max(0, layer.count - 1))
        }
        let crossMax = crossTotals.max() ?? 0
        var offset = margin
        var rects: [String: CGRect] = [:]
        for (li, layer) in layers.enumerated() {
            let thickness = layer.map { along(sizes[$0]!.size) }.max() ?? 0
            var c = margin + (crossMax - crossTotals[li]) / 2
            for id in layer {
                let s = sizes[id]!.size
                let a = offset + (thickness - along(s)) / 2
                rects[id] = leftToRight ? CGRect(x: a, y: c, width: s.width, height: s.height)
                                        : CGRect(x: c, y: a, width: s.width, height: s.height)
                c += cross(s) + gapCross
            }
            offset += thickness + gapAlong
        }
        let alongTotal = offset - gapAlong + margin
        size = leftToRight ? CGSize(width: alongTotal, height: crossMax + 2 * margin)
                           : CGSize(width: crossMax + 2 * margin, height: alongTotal)

        boxes = graph.nodes.compactMap { node in
            guard let rect = rects[node.id], let s = sizes[node.id] else { return nil }
            return Box(id: node.id, label: node.label, shape: node.shape, rect: rect, textWidth: s.text + 12)
        }
        for (i, edge) in graph.edges.enumerated() where edge.from != edge.to {
            guard let a = rects[edge.from], let b = rects[edge.to],
                  let sa = byID[edge.from]?.shape, let sb = byID[edge.to]?.shape else { continue }
            let ca = CGPoint(x: a.midX, y: a.midY), cb = CGPoint(x: b.midX, y: b.midY)
            arrows.append(Arrow(id: i, from: Self.edgePoint(a, sa, toward: cb), to: Self.edgePoint(b, sb, toward: ca), label: edge.label))
        }
    }

    /// Where a line from the box centre towards `target` leaves the box outline.
    static func edgePoint(_ rect: CGRect, _ shape: MermaidGraph.Shape, toward target: CGPoint) -> CGPoint {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let dx = target.x - c.x, dy = target.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let hw = rect.width / 2, hh = rect.height / 2
        let t: CGFloat
        switch shape {
        case .diamond: t = 1 / (abs(dx) / hw + abs(dy) / hh)
        default: t = min(dx == 0 ? .infinity : hw / abs(dx), dy == 0 ? .infinity : hh / abs(dy))
        }
        return CGPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    /// Rough text width: CJK characters are about twice as wide as Latin ones.
    static func textWidth(_ s: String) -> CGFloat {
        s.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? font : font * 0.62) }
    }
}
