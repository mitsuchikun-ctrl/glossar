import ReaderCore
import SwiftUI

/// A flowchart drawn at its natural size (`DiagramLayout.size`); the block scales it to the sidebar.
struct DiagramContent: View {
    let layout: DiagramLayout
    @Environment(\.visualExporting) private var exporting

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.arrows) { arrow in
                ArrowShape(from: arrow.from, to: arrow.to)
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
            ForEach(layout.boxes) { box in
                nodeBody(box)
                    .frame(width: box.rect.width, height: box.rect.height)
                    .position(x: box.rect.midX, y: box.rect.midY)
            }
            ForEach(layout.arrows) { arrow in
                if let label = arrow.label {
                    Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .background(exporting ? Color.white.opacity(0.85) : Color(nsColor: .textBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                        .position(x: (arrow.from.x + arrow.to.x) / 2, y: (arrow.from.y + arrow.to.y) / 2)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func nodeBody(_ box: DiagramLayout.Box) -> some View {
        ZStack {
            switch box.shape {
            case .rect: NodeOutline(shape: RoundedRectangle(cornerRadius: 3))
            case .rounded: NodeOutline(shape: Capsule())
            case .diamond: NodeOutline(shape: DiamondShape())
            }
            Text(box.label).font(.system(size: DiagramLayout.font)).foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .frame(width: box.textWidth)
        }
    }
}

private struct NodeOutline<S: Shape>: View {
    let shape: S
    var body: some View {
        shape.fill(Color.primary.opacity(0.05))
            .overlay { shape.stroke(Color.primary.opacity(0.35), lineWidth: 1) }
    }
}

private nonisolated struct DiamondShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath()
        return p
    }
}

/// A line with an open arrowhead at `to`.
private nonisolated struct ArrowShape: Shape {
    let from: CGPoint
    let to: CGPoint
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: from); p.addLine(to: to)
        let angle = atan2(to.y - from.y, to.x - from.x), head: CGFloat = 7, spread: CGFloat = 0.45
        for side in [-spread, spread] {
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x - head * cos(angle + side), y: to.y - head * sin(angle + side)))
        }
        return p
    }
}
