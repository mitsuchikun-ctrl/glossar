import Charts
import ReaderCore
import SwiftUI

/// A bar, line or pie chart drawn with Swift Charts in system colours (Light and Dark).
/// One series uses the accent colour; several series (or the slices of a pie) use a small fixed palette.
struct ChartContent: View {
    let spec: ChartSpec
    var large = false
    var showTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showTitle, let title = spec.title {
                // Keeps clear of the hover buttons (about 84 pt) in the corner.
                Text(title).font(large ? .headline : .subheadline.weight(.semibold)).padding(.trailing, 84)
            }
            switch spec.kind {
            case .bar: bar
            case .line: line
            case .pie: pie
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var plotHeight: CGFloat { spec.kind == .pie ? (large ? 260 : 150) : (large ? 320 : 190) }
    private var pointCount: Int { spec.drawnSeries.reduce(0) { $0 + $1.points.count } }
    private var seriesNames: [String] {
        var seen = Set<String>(), out: [String] = []
        for s in spec.drawnSeries where seen.insert(s.name).inserted { out.append(s.name) }
        return out
    }

    private func valueText(_ y: Double) -> String {
        let n = ChartSpec.formatNumber(y)
        guard let unit = spec.unit else { return n }
        return unit == "%" ? n + "%" : n + " " + unit
    }

    /// Value above a bar or point, with the unit; `.primary` so it reads in Light and Dark.
    private func valueLabel(_ y: Double) -> some View {
        Text(valueText(y)).font((large ? Font.callout : .caption2).monospacedDigit()).foregroundStyle(.primary.opacity(0.8)).fixedSize()
    }

    private var yAxisTitle: String { spec.unit ?? "" }

    private var bar: some View {
        Chart {
            ForEach(Array(spec.series.enumerated()), id: \.offset) { _, s in
                ForEach(Array(s.points.enumerated()), id: \.offset) { _, p in
                    BarMark(x: .value("x", p.x), y: .value("y", p.y))
                        .foregroundStyle(by: .value("Series", s.name))
                        .position(by: .value("Series", s.name))
                        .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .padScale)) {
                            if pointCount <= 14 { valueLabel(p.y) }
                        }
                }
            }
        }
        .seriesColors(seriesNames)
        .largeLegend(large ? seriesNames : nil, position: .bottom)
        .chartYAxisLabel(yAxisTitle, alignment: .trailing)
        .chartXAxis { AxisMarks { AxisValueLabel().font(large ? .callout : .caption2) } }
        .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel().font(large ? .callout : .caption2) } }
        .frame(height: plotHeight)
    }

    private var line: some View {
        Chart {
            ForEach(Array(spec.series.enumerated()), id: \.offset) { _, s in
                ForEach(Array(s.points.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("x", p.x), y: .value("y", p.y), series: .value("Series", s.name))
                        .foregroundStyle(by: .value("Series", s.name))
                    PointMark(x: .value("x", p.x), y: .value("y", p.y))
                        .foregroundStyle(by: .value("Series", s.name))
                        .symbolSize(large ? 40 : 24)
                        .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .padScale)) {
                            if pointCount <= 10 { valueLabel(p.y) }
                        }
                }
            }
        }
        .seriesColors(seriesNames)
        .largeLegend(large ? seriesNames : nil, position: .bottom)
        .chartYAxisLabel(yAxisTitle, alignment: .trailing)
        .chartXAxis { AxisMarks { AxisValueLabel().font(large ? .callout : .caption2) } }
        .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel().font(large ? .callout : .caption2) } }
        .frame(height: plotHeight)
    }

    private var pie: some View {
        let points = spec.drawnSeries.first?.points ?? []
        let labels = points.map { "\($0.x)  \(valueText($0.y))" }
        return Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                SectorMark(angle: .value("y", max(p.y, 0)), innerRadius: .ratio(0.55), angularInset: 1)
                    .cornerRadius(2)
                    .foregroundStyle(by: .value("x", labels[i]))
            }
        }
        .seriesColors(labels)
        .chartLegend(position: .trailing, alignment: .center, spacing: 12)
        .largeLegend(large ? labels : nil, position: .trailing)
        .frame(height: plotHeight)
    }
}

private extension View {
    /// Colours by series name; a single series gets the accent colour and no legend.
    func seriesColors(_ names: [String]) -> some View {
        let colors = (0..<names.count).map { ChartPalette.color($0) }
        return chartForegroundStyleScale(domain: names, range: colors)
            .chartLegend(names.count > 1 ? .visible : .hidden)
    }
}

private extension View {
    /// Enlarged view: the default legend text is caption-sized, so draw one at body size instead.
    @ViewBuilder
    func largeLegend(_ names: [String]?, position: AnnotationPosition) -> some View {
        if let names, names.count > 1 {
            chartLegend(position: position, alignment: .center, spacing: 16) {
                let items = ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                    HStack(spacing: 6) {
                        Circle().fill(ChartPalette.color(i)).frame(width: 10, height: 10)
                        Text(name).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if position == .trailing {
                    VStack(alignment: .leading, spacing: 8) { items }
                } else {
                    HStack(spacing: 16) { items }
                }
            }
        } else {
            self
        }
    }
}

enum ChartPalette {
    private static let palette: [Color] = [.accentColor, .orange, .green, .purple, .pink, .teal, .yellow, .indigo]
    static func color(_ i: Int) -> Color { palette[i % palette.count] }
}
