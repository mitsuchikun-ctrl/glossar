import AppKit
import Observation
import SwiftUI

// The views the guide controller hosts.

/// Pointer + ring, drawn with Core Animation (no SwiftUI: a hosting view in this full-window panel looped
/// AppKit's constraint pass). Never takes clicks, hidden from VoiceOver (the label carries the words). Only small
/// targets get them: a big target (the page) has `ring == nil`. Coordinates: top-left origin (flipped).
final class GuidePointerView: NSView {
    private let ringLayer = CAShapeLayer()
    private let pulseLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    private var ring: CGRect?
    private var shown = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        ringLayer.fillColor = nil
        ringLayer.lineWidth = 2
        let dot = CGPath(ellipseIn: CGRect(x: -7, y: -7, width: 14, height: 14), transform: nil)
        pulseLayer.path = dot
        dotLayer.path = dot
        dotLayer.strokeColor = NSColor.white.cgColor
        dotLayer.lineWidth = 2
        dotLayer.shadowOpacity = 0.2
        dotLayer.shadowRadius = 2
        dotLayer.shadowOffset = CGSize(width: 0, height: -1)
        for sub in [ringLayer, pulseLayer, dotLayer] { layer?.addSublayer(sub); sub.opacity = 0 }
        applyColors()
    }

    /// The accent colour is a System Settings choice that can change while the guide is open: listen only while
    /// this view is on screen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let accentObserver { NotificationCenter.default.removeObserver(accentObserver) }
        accentObserver = nil
        guard window != nil else { return }
        applyColors()
        accentObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyColors() }
        }
    }

    private var accentObserver: (any NSObjectProtocol)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// Layers hold fixed CGColors: resolve the accent for the current appearance (Light/Dark) again on every change.
    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ringLayer.strokeColor = accent.cgColor
            pulseLayer.fillColor = accent.withAlphaComponent(0.35).cgColor
            dotLayer.fillColor = accent.cgColor
            CATransaction.commit()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows the ring around `ring` (view coordinates) and the dot on its top-trailing corner; nil hides both.
    /// `glide` moves from the last target in 0.5 s (never under Reduce Motion).
    func update(ring newRing: CGRect?, glide: Bool) {
        let animate = glide && shown && ring != nil && newRing != nil && !Motion.reduce
        CATransaction.begin()
        CATransaction.setDisableActions(!animate)
        if animate {
            CATransaction.setAnimationDuration(0.5)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        }
        if let newRing {
            let box = newRing.insetBy(dx: -4, dy: -4)
            ringLayer.path = CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil)
            let corner = CGPoint(x: min(box.maxX, bounds.width - 10), y: max(box.minY, 10))
            pulseLayer.position = corner
            dotLayer.position = corner
            for sub in [ringLayer, dotLayer] { sub.opacity = 1 }
            pulseLayer.opacity = Motion.reduce ? 0 : 1
        } else {
            for sub in [ringLayer, pulseLayer, dotLayer] { sub.opacity = 0 }
        }
        CATransaction.commit()
        ring = newRing
        shown = newRing != nil
        updatePulse()
    }

    /// Appear in place next time (a new host window, or the guide hid).
    func reset() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sub in [ringLayer, pulseLayer, dotLayer] { sub.opacity = 0 }
        CATransaction.commit()
        ring = nil
        shown = false
        updatePulse()
    }

    private func updatePulse() {
        guard shown, !Motion.reduce else { pulseLayer.removeAnimation(forKey: "pulse"); return }
        guard pulseLayer.animation(forKey: "pulse") == nil else { return }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 2.4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.3
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseLayer.add(group, forKey: "pulse")
    }
}


/// Popover material that stays active in the guide's non-key panel.
private struct GuideMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.state = .active
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The label: instruction, one tip, the stop's own content, then Skip / Back and the one primary action.
/// The "n of m" counter belongs to the reading tour only.
struct GuideLabelView: View {
    let model: HelperModel

    static let width: CGFloat = 300
    var body: some View {
        if let stop = model.currentStop {
            Group {
                if model.isShowingTip { tipBody(stop) } else { guideBody(stop) }
            }
            .padding(14)
            .frame(width: Self.width, alignment: .leading)
            .background {
                GuideMaterial()
                // A faint tint so grey text keeps its contrast over the white page.
                Color.primary.opacity(0.04)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// A one-time tip: one line and a small ✕.
    private func tipBody(_ stop: HelperStop) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(stop.instruction)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button { TipCenter.shared.dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("Close"))
        }
        .accessibilityElement(children: .contain)
    }

    /// A guide card: the line, an optional warning, the card's own buttons, then Skip / Back and the primary action.
    private func guideBody(_ stop: HelperStop) -> some View {
        let count = model.counter(for: stop)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(stop.instruction)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if let count {
                        Text(L10n.tr("%d of %d", count.index, count.count))
                            .font(.system(size: 13)).foregroundStyle(Color.primary.opacity(0.7)).monospacedDigit()
                            .fixedSize()
                    }
                }
                if !stop.tip.isEmpty {
                    Text(stop.tip).font(.system(size: 13)).foregroundStyle(Color.primary.opacity(0.75))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(stop.tip.isEmpty ? stop.instruction : "\(stop.instruction). \(stop.tip)")

            if stop.content != .none {
                HelperStepContentView(model: model, stop: stop)
            }

            if !model.ownsButtons {
                HStack(spacing: 12) {
                    if !model.isLastStop {
                        Button(model.skipTitle) { model.skip() }.quietAction()
                    }
                    if model.canGoBack {
                        Button(L10n.tr("Back")) { model.back() }.quietAction()
                    }
                    Spacer(minLength: 0)
                    if model.isLastStop {
                        Button(model.lastButtonTitle) { model.pressLast() }.buttonStyle(.primaryAction)
                    } else if stop.content == .none,
                              stop.advancesOn == nil || stop.id.hasPrefix("tour.") || stop.id.hasPrefix("more.") {
                        Button(L10n.tr("Next")) { model.next() }.buttonStyle(.primaryAction)
                    }
                }
            }
        }
    }
}

/// A borderless window that never becomes key or main, so the document window keeps focus.
final class GuidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    convenience init(takesClicks: Bool) {
        self.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        ignoresMouseEvents = !takesClicks
    }
}

/// Hosting view for the label: first click works without focusing the panel; tells the controller when the
/// label's fitted size changes (a new stop, content growing).
final class GuideHostingView<Content: View>: NSHostingView<Content> {
    var onSizeChange: (@MainActor () -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        Task { @MainActor [weak self] in self?.onSizeChange?() }
    }
}
