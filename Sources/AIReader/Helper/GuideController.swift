import AppKit
import Observation
import SwiftUI

// One guide at a time. It lives in two borderless child windows of the window that holds the current stop's
// anchor (or of the front Glossar window when the stop has no anchor or its control isn't on screen):
//  - the pointer layer: as big as the host, `ignoresMouseEvents = true`, so every click goes to the real controls;
//  - the label panel: sized to its content, the only part that takes clicks.
// Child windows move with their parent; resizes and anchor changes are followed here. Nothing here ever touches
// the real pointer. The guide hides while Glossar isn't the active app.

@MainActor
final class GuideController {
    static let shared = GuideController()

    private var model: HelperModel?
    private let registeredWindows = NSHashTable<NSWindow>.weakObjects()
    private var observers: [any NSObjectProtocol] = []

    private var pointerView: GuidePointerView?
    private var pointerPanel: GuidePanel?
    private var labelPanel: GuidePanel?
    private var labelHost: GuideHostingView<GuideLabelView>?

    private weak var hostWindow: NSWindow?
    private var shownStopID: String?
    private var announcedStopID: String?
    /// The ring in the layer's coordinates (origin top-left) of the current placement, nil = label centred.
    private var currentRing: CGRect?

    // MARK: Registration

    func register(_ window: NSWindow, model: HelperModel) {
        self.model = model
        registeredWindows.add(window)
        startIfNeeded()
        scheduleRefresh()
    }

    func unregister(_ window: NSWindow) {
        registeredWindows.remove(window)
        scheduleRefresh()
    }

    // MARK: Inputs

    private func startIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
            NSWindow.didChangeScreenNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMoveNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Read what we need from the notification before hopping, so `note` itself isn't sent across.
                let isGuidePanel = note.object is GuidePanel
                let closingID = note.name == NSWindow.willCloseNotification
                    ? (note.object as? NSWindow).map(ObjectIdentifier.init) : nil
                MainActor.assumeIsolated {
                    guard let self, !isGuidePanel else { return }
                    // A host that closes (a sheet, the Settings window) takes the guide windows down with it at once.
                    if let closingID, let host = self.hostWindow, ObjectIdentifier(host) == closingID {
                        self.hide()
                    }
                    self.scheduleRefresh()
                }
            }
            observers.append(token)
        }
        track()
    }

    /// Re-run `refresh()` whenever the stop, the position or any anchor frame changes.
    private func track() {
        withObservationTracking {
            _ = model?.currentStop
            _ = model?.position
            _ = model?.canGoBack
            _ = HelperAnchorRegistry.shared.frames
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.refresh()
                self?.track()
            }
        }
    }

    /// After the current event (a closing window is still "visible" inside its own willClose).
    private func scheduleRefresh() {
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.refresh()
        }
    }

    // MARK: Refresh

    private struct Placement {
        let window: NSWindow
        /// In the window's base coordinates (AppKit, origin bottom-left).
        let anchorRect: CGRect?
    }

    private func refresh() {
        // --demo-helper keeps the guide visible in the background, for screenshots and checks.
        guard let model, let stop = model.currentStop, NSApp.isActive || LaunchOptions.demoHelper,
              let placement = choosePlacement(for: stop) else {
            hide()
            return
        }
        let window = placement.window
        let hostChanged = hostWindow !== window
        let stopChanged = shownStopID != stop.id
        ensurePanels(on: window)

        let frame = window.frame
        if pointerPanel?.frame != frame { pointerPanel?.setFrame(frame, display: false) }

        // A big target (the page, > ~40% of the window): no ring, no pointer, the label docks at the bottom.
        let target = placement.anchorRect.map {
            CGRect(x: $0.minX, y: frame.height - $0.maxY, width: $0.width, height: $0.height)
        }
        let isBig = target.map {
            stop.anchor == .documentPage || $0.width * $0.height > 0.4 * frame.width * frame.height
        } ?? false
        let ring = isBig ? nil : target
        currentRing = ring
        pointerView?.update(ring: ring, glide: stopChanged && !hostChanged)

        hostWindow = window
        shownStopID = stop.id
        if announcedStopID != stop.id {
            announcedStopID = stop.id
            announce(stop)
        }
        layoutLabel()
    }

    // MARK: Where to draw

    private func isUsable(_ window: NSWindow) -> Bool {
        guard !(window is GuidePanel), window.isVisible, !window.isMiniaturized, window.isOnActiveSpace else { return false }
        if let group = window.tabGroup, group.selectedWindow !== window { return false }
        return true
    }

    private func choosePlacement(for stop: HelperStop) -> Placement? {
        let ordered = NSApp.orderedWindows.filter(isUsable)
        if let id = stop.anchor, let perWindow = HelperAnchorRegistry.shared.frames[id] {
            for window in ordered {
                if let frame = perWindow[window.windowNumber], frame.rectInWindow.width > 1, frame.rectInWindow.height > 1 {
                    return Placement(window: window, anchorRect: frame.rectInWindow)
                }
            }
        }
        // No anchor, or its control isn't on screen: the label docks in the front Glossar window (or sheet).
        for window in ordered where registeredWindows.contains(window) || window.sheetParent != nil {
            return Placement(window: window, anchorRect: nil)
        }
        return nil
    }

    // MARK: Windows

    private func ensurePanels(on window: NSWindow) {
        if pointerPanel == nil {
            let pointer = GuidePanel(takesClicks: false)
            // Plain Core Animation, not SwiftUI: a hosting view in a panel that follows its host window's frame
            // looped AppKit's constraint pass while Settings sized itself (crash, 2026-12-11).
            let view = GuidePointerView()
            pointer.contentView = view
            pointerView = view
            pointer.setAccessibilityElement(false)
            pointerPanel = pointer
        }
        if labelPanel == nil, let model {
            let host = GuideHostingView(rootView: GuideLabelView(model: model))
            host.sizingOptions = [.intrinsicContentSize] // fittingSize for placement; never the panel's min/max size
            host.onSizeChange = { [weak self] in self?.layoutLabel() }
            let label = GuidePanel(takesClicks: true)
            label.contentView = host
            label.setAccessibilityLabel(L10n.tr("Guide"))
            labelHost = host
            labelPanel = label
        }
        guard let pointerPanel, let labelPanel else { return }
        if pointerPanel.parent !== window {
            pointerPanel.parent?.removeChildWindow(pointerPanel)
            labelPanel.parent?.removeChildWindow(labelPanel)
            window.addChildWindow(pointerPanel, ordered: .above)
            window.addChildWindow(labelPanel, ordered: .above)
            // A different host: appear in place instead of gliding from the old window.
            pointerView?.reset()
        }
    }

    private func hide() {
        for panel in [pointerPanel, labelPanel] {
            guard let panel else { continue }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        hostWindow = nil
        shownStopID = nil
        pointerView?.reset()
        currentRing = nil
    }

    /// Size the label to its content and place it. Small target: 12 pt from the ring (below, above, right, left),
    /// inside the host if it fits, else anywhere on the screen, never over the target. No ring: docked at the
    /// bottom centre of the host, 24 pt above its edge.
    /// The label's opacity when it can't avoid covering controls: see-through but still readable.
    private static let coveringAlpha: CGFloat = 0.8

    private func layoutLabel() {
        guard let host = hostWindow, let labelPanel, let labelHost else { return }
        let size = labelHost.fittingSize
        guard size.width > 1, size.height > 1 else { return }
        let hostFrame = host.frame
        let screen = (host.screen ?? NSScreen.main)?.visibleFrame ?? hostFrame
        let screenBounds = screen.insetBy(dx: 8, dy: 8)

        var origin: CGPoint // AppKit screen coordinates, origin bottom-left
        // Settings and sheets (small windows full of controls): the label sits OUTSIDE the window, beside it,
        // so it never covers a control there (owner decision 2026-12-11). The ring still marks the control.
        let parentFrame = host.sheetParent?.frame
        let isControlWindow = host.sheetParent != nil || hostFrame.width < 800
        if isControlWindow {
            let keepClear = parentFrame.map { hostFrame.union($0) } ?? hostFrame
            let anchorY: CGFloat = currentRing.map { hostFrame.maxY - $0.midY } ?? keepClear.midY
            let gap: CGFloat = 12
            let y = anchorY - size.height / 2
            let candidates = [
                CGRect(x: keepClear.maxX + gap, y: y, width: size.width, height: size.height),
                CGRect(x: keepClear.minX - gap - size.width, y: y, width: size.width, height: size.height),
                CGRect(x: keepClear.midX - size.width / 2, y: keepClear.minY - gap - size.height,
                       width: size.width, height: size.height),
                CGRect(x: keepClear.midX - size.width / 2, y: keepClear.maxY + gap, width: size.width, height: size.height),
            ]
            var chosen: CGRect?
            for var rect in candidates {
                rect.origin.y = max(screenBounds.minY, min(rect.origin.y, screenBounds.maxY - size.height))
                if screenBounds.contains(rect), !rect.intersects(keepClear) { chosen = rect; break }
            }
            // No room around the window (a small screen): beside it anyway, and see-through (owner idea 2026-12-11)
            // so the controls it covers stay visible.
            origin = (chosen ?? candidates[0]).origin
            labelPanel.alphaValue = chosen == nil ? Self.coveringAlpha : 1
        } else if let ring = currentRing {
            // The ring as drawn (4 pt outside the control) in screen coordinates.
            let box = CGRect(x: hostFrame.minX + ring.minX, y: hostFrame.maxY - ring.maxY,
                             width: ring.width, height: ring.height).insetBy(dx: -4, dy: -4)
            let gap: CGFloat = 12
            // Same rule as Settings (owner decision 2026-12-11): the label never covers the panel the control lives
            // in. A control in the AI sidebar (right part of the window, below the toolbar) keeps the whole sidebar
            // column clear, so the label sits beside it, over the page, level with the control.
            let inSidebar = ring.minX > hostFrame.width * 0.5 && ring.minY > 60
            // An open sidebar (its Ask box is on screen) stays clear for every target, toolbar buttons included:
            // its chat is content the reader needs (D21).
            let sidebarColumn: CGRect? = HelperAnchorRegistry.shared.frames[.askField]?[host.windowNumber]
                .map { CGRect(x: hostFrame.minX + $0.rectInWindow.minX - 8, y: hostFrame.minY,
                              width: hostFrame.maxX - (hostFrame.minX + $0.rectInWindow.minX - 8),
                              height: hostFrame.height) }
            let keepClear = inSidebar
                ? CGRect(x: box.minX - 8, y: hostFrame.minY, width: hostFrame.maxX - (box.minX - 8), height: hostFrame.height)
                : sidebarColumn.map { box.union($0) } ?? box
            let y = max(hostFrame.minY + 12, min(box.midY - size.height / 2, hostFrame.maxY - 64 - size.height))
            var candidates: [CGRect] = []
            if inSidebar {
                candidates.append(CGRect(x: keepClear.minX - gap - size.width, y: y, width: size.width, height: size.height))
            } else {
                if let sidebarColumn, box.maxX > sidebarColumn.minX {
                    // A toolbar button above the open sidebar: just under the toolbar, on the page side.
                    candidates.append(CGRect(x: sidebarColumn.minX - gap - size.width, y: box.minY - gap - size.height,
                                             width: size.width, height: size.height))
                }
                candidates += [
                    CGRect(x: box.midX - size.width / 2, y: box.minY - gap - size.height, width: size.width, height: size.height),
                    CGRect(x: box.midX - size.width / 2, y: box.maxY + gap, width: size.width, height: size.height),
                    CGRect(x: box.maxX + gap, y: box.midY - size.height / 2, width: size.width, height: size.height),
                    CGRect(x: box.minX - gap - size.width, y: box.midY - size.height / 2, width: size.width, height: size.height),
                ]
            }
            var chosen: CGRect?
            for bounds in [hostFrame.insetBy(dx: 12, dy: 12), screenBounds] where chosen == nil {
                for var rect in candidates {
                    rect.origin.x = max(bounds.minX, min(rect.origin.x, bounds.maxX - size.width))
                    rect.origin.y = max(bounds.minY, min(rect.origin.y, bounds.maxY - size.height))
                    if bounds.contains(rect), !rect.intersects(keepClear) { chosen = rect; break }
                }
            }
            // No room: over it anyway, see-through so the controls behind stay visible.
            origin = (chosen ?? candidates[0]).origin
            labelPanel.alphaValue = chosen == nil ? Self.coveringAlpha : 1
        } else {
            origin = CGPoint(x: hostFrame.midX - size.width / 2, y: hostFrame.minY + 24)
            labelPanel.alphaValue = 1
        }
        origin.x = max(screenBounds.minX, min(origin.x, screenBounds.maxX - size.width))
        origin.y = max(screenBounds.minY, min(origin.y, screenBounds.maxY - size.height))

        let frame = NSRect(origin: origin, size: size)
        if labelPanel.frame != frame { labelPanel.setFrame(frame, display: true) }
        if !labelPanel.isVisible { labelPanel.orderFront(nil) }
    }

    private func announce(_ stop: HelperStop) {
        let text = stop.tip.isEmpty ? stop.instruction : "\(stop.instruction). \(stop.tip)"
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
