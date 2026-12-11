import SwiftUI

/// The sidebar's one small-button style: at least a 22×22 pt hit area, radius 6, a soft fill on hover
/// (primary 0.06) and when pressed (0.12), the icon in `.secondary`. Used for Save / Share under answers,
/// the ✕ on cards, and the notes panel's icons. A label (Save) widens it; an icon alone stays square.
struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietIconButton(configuration: configuration)
    }

    private struct QuietIconButton: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .frame(minWidth: 22, minHeight: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(fillOpacity))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .opacity(isEnabled ? 1 : 0.6)
                .onHover { hovering = $0 }
                .animation(Motion.reduce ? nil : .easeOut(duration: 0.12), value: hovering)
        }

        private var fillOpacity: Double {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return 0.12 }
            return hovering ? 0.06 : 0
        }
    }
}

extension ButtonStyle where Self == QuietIconButtonStyle {
    static var quietIcon: QuietIconButtonStyle { QuietIconButtonStyle() }
}
