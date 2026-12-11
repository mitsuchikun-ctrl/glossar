import Foundation

/// The bilingual view's text size factor: 0.8 to 1.6 in steps of 0.1 (1.0 = normal).
public enum TextScale {
    public static let range: ClosedRange<Double> = 0.8...1.6
    public static let step = 0.1
    public static let normal = 1.0

    /// Clamped to the range and snapped to a step (so repeated +/- never drifts, e.g. 1.2000000000000002).
    public static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return normal }
        let snapped = (value / step).rounded() * step
        return min(max((snapped * 10).rounded() / 10, range.lowerBound), range.upperBound)
    }

    public static func stepped(_ value: Double, by direction: Int) -> Double {
        clamp(clamp(value) + Double(direction) * step)
    }
}
