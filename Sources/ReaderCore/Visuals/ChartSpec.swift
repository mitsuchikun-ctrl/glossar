import Foundation

/// The small JSON a model writes inside a ```chart block:
/// `{"type":"bar|line|pie","title":"…","unit":"…","series":[{"name":"…","points":[{"x":"…","y":number}]}]}`.
/// Decoding is lenient about small slips (missing type means bar, numbers as x labels, y as a numeric string)
/// and strict about the rest: no data means `nil`, and the app shows the source instead of a half chart.
public struct ChartSpec: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable { case bar, line, pie }

    public struct Point: Sendable, Equatable {
        public var x: String
        public var y: Double
        public init(x: String, y: Double) { self.x = x; self.y = y }
    }

    public struct Series: Sendable, Equatable {
        public var name: String
        public var points: [Point]
        public init(name: String, points: [Point]) { self.name = name; self.points = points }
    }

    public var kind: Kind
    public var title: String?
    public var unit: String?
    public var series: [Series]

    public init(kind: Kind, title: String? = nil, unit: String? = nil, series: [Series]) {
        self.kind = kind; self.title = title; self.unit = unit; self.series = series
    }

    /// Series drawn: a pie draws the first series only.
    public var drawnSeries: [Series] { kind == .pie ? Array(series.prefix(1)) : series }

    public static func decode(_ source: String) -> ChartSpec? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let kind = (root["type"] as? String).flatMap { Kind(rawValue: $0.lowercased()) }
        if root["type"] != nil, kind == nil { return nil }
        guard let rawSeries = root["series"] as? [[String: Any]] else { return nil }
        var series: [Series] = []
        for (i, raw) in rawSeries.enumerated() {
            guard let rawPoints = raw["points"] as? [[String: Any]] else { return nil }
            var points: [Point] = []
            for p in rawPoints {
                guard let x = label(p["x"]), let y = number(p["y"]) else { return nil }
                points.append(Point(x: x, y: y))
            }
            guard !points.isEmpty else { return nil }
            series.append(Series(name: (raw["name"] as? String) ?? (rawSeries.count > 1 ? "\(i + 1)" : ""), points: points))
        }
        guard !series.isEmpty else { return nil }
        return ChartSpec(kind: kind ?? .bar,
                         title: nonEmpty(root["title"] as? String),
                         unit: nonEmpty(root["unit"] as? String),
                         series: series)
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func label(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return formatNumber(n.doubleValue) }
        return nil
    }

    private static func number(_ v: Any?) -> Double? {
        let d: Double?
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { d = n.doubleValue }
        else if let s = v as? String { d = Double(s.trimmingCharacters(in: .whitespaces)) }
        else { d = nil }
        guard let d, d.isFinite else { return nil }
        return d
    }

    /// "62", "1187", "0.5": no trailing zeros, no grouping (exact numbers stay as written).
    public static func formatNumber(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var s = String(format: "%.4f", value)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }
}
