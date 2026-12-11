import SwiftUI

// Link rule (design.md D15, owner decision 2026-12-10).

extension View {
    /// A link that does or changes something (Retry, Use <model>, Open Settings…, Get API key ↗): accent colour,
    /// callout size.
    func actionLink() -> some View {
        buttonStyle(.link).font(.callout)
    }

    /// A link that only shows or hides something (More / Less): grey, caption size.
    func revealLink() -> some View {
        buttonStyle(.plain).foregroundStyle(.secondary).font(.caption)
    }
}
