import ReaderCore
import SwiftUI

/// One stable row while a request is in flight: spinner + label. After 2 s with no word it names the model;
/// while the model reasons it counts the seconds (monospaced digits, so nothing jumps).
struct WaitingRow: View {
    let message: ChatMessage

    var body: some View {
        TimelineView(.periodic(from: message.startedAt, by: 1)) { context in
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(label(at: context.date))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label(at: context.date).isEmpty ? L10n.tr("Waiting\u{2026}") : label(at: context.date))
        }
    }

    private func label(at now: Date) -> String {
        if message.thinking {
            let seconds = max(0, Int(now.timeIntervalSince(message.thinkStartedAt ?? message.startedAt)))
            return L10n.tr("Thinking\u{2026} %d s", seconds)
        }
        if now.timeIntervalSince(message.startedAt) >= 2 { return L10n.tr("Waiting for %@\u{2026}", message.model) }
        return ""
    }
}

/// "Thought for 62 s ›": the reasoning, collapsed. Expanding shows it (secondary, selectable, scrolls past 8 lines).
struct ThoughtRow: View {
    let message: ChatMessage
    @State private var expanded = false
    private static let lineHeight: CGFloat = {
        let f = NSFont.preferredFont(forTextStyle: .callout)
        return ceil(f.ascender - f.descender + f.leading)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(Motion.quick) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.tr("Thought for %d s", message.thoughtSeconds ?? 0)).monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityValue(expanded ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
            if expanded {
                ClippedScroll(maxHeight: 8 * Self.lineHeight) {
                    Text(message.reasoning)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.opacity)
            }
        }
    }
}

/// The one-time line explaining why Translate is slow with a thinking model.
struct ThinkTip: View {
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("This model thinks before answering, so Translate is slow. Turn thinking off in LM Studio, or choose a faster model."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.tr("Open Settings\u{2026}"), action: openSettings)
                .buttonStyle(.bordered).controlSize(.small)
        }
    }
}
