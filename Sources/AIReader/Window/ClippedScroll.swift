import SwiftUI

/// Content that scrolls only when taller than `maxHeight`; shorter content takes exactly its own height.
struct ClippedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .scrollBounceBehavior(.basedOnSize)
    }
}
