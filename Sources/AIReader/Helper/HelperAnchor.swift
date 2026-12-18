import AppKit
import Observation
import SwiftUI

// Why a registry and not anchorPreference: toolbar items, the Settings window and sheets are outside the
// document content's preference tree. Each tagged control reports its frame in its own window's coordinates;
// the overlay of that window reads it.

/// A tagged control's frame: window number + rect in that window's coordinates (AppKit, origin bottom-left).
struct HelperAnchorFrame: Equatable {
    var windowNumber: Int
    var rectInWindow: CGRect
}

@MainActor @Observable
final class HelperAnchorRegistry {
    static let shared = HelperAnchorRegistry()

    /// id → window number → frame. Several windows can show the same control (two documents).
    private(set) var frames: [HelperAnchorID: [Int: HelperAnchorFrame]] = [:]

    func update(_ id: HelperAnchorID, _ frame: HelperAnchorFrame) {
        if frames[id]?[frame.windowNumber] != frame { frames[id, default: [:]][frame.windowNumber] = frame }
    }

    func remove(_ id: HelperAnchorID, windowNumber: Int) {
        frames[id]?[windowNumber] = nil
    }

    /// The frame in `windowNumber` if given, else in the key window, else any.
    func frame(for id: HelperAnchorID, in windowNumber: Int? = nil) -> HelperAnchorFrame? {
        guard let all = frames[id] else { return nil }
        if let windowNumber { return all[windowNumber] }
        if let key = NSApp.keyWindow?.windowNumber, let frame = all[key] { return frame }
        return all.values.first
    }
}

extension EnvironmentValues {
    /// False on the invisible copies of a view that only measure it (Settings → Model): they must not register anchors.
    @Entry var helperAnchorsEnabled = true
}

extension View {
    /// Tags a control so the guide can point at it.
    func helperAnchor(_ id: HelperAnchorID) -> some View {
        modifier(HelperAnchorTag(id: id))
    }
}

private struct HelperAnchorTag: ViewModifier {
    let id: HelperAnchorID
    @Environment(\.helperAnchorsEnabled) private var enabled

    func body(content: Content) -> some View {
        if enabled { content.background(HelperAnchorReporter(id: id)) } else { content }
    }
}

private struct HelperAnchorReporter: NSViewRepresentable {
    let id: HelperAnchorID

    func makeNSView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.id = id
        return view
    }

    func updateNSView(_ view: ReportingView, context: Context) {
        view.id = id
        view.report()
    }

    static func dismantleNSView(_ view: ReportingView, coordinator: ()) {
        view.forget()
    }

    final class ReportingView: NSView {
        var id: HelperAnchorID?
        private var reportedWindow: Int?
        private var scrollToken: (any NSObjectProtocol)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { forget() } else { watchScrolling(); watchWindowSize(); report() }
        }

        private var resizeToken: (any NSObjectProtocol)?

        /// A window that grows (a sheet getting taller) moves this control in window coordinates (origin bottom-left)
        /// without laying it out again: report again on every resize.
        private func watchWindowSize() {
            if let resizeToken { NotificationCenter.default.removeObserver(resizeToken) }
            resizeToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
        }

        /// A control inside a scroll view (the Settings form) moves without its own layout: follow the scrolling.
        private func watchScrolling() {
            if let scrollToken { NotificationCenter.default.removeObserver(scrollToken) }
            scrollToken = nil
            guard let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            scrollToken = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
        }

        override func layout() {
            super.layout()
            report()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            report()
        }

        private var reportScheduled = false
        private var lastRect: CGRect?

        /// Called from layout: never change observed state inside a layout pass (it makes the window lay out
        /// again, and AppKit crashes after too many constraint passes). Report once, right after this pass.
        func report() {
            guard !reportScheduled else { return }
            reportScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reportScheduled = false
                    self.reportNow()
                }
            }
            // A control that slides in (the sidebar's show transition) moves without another layout pass:
            // look again once the motion has settled, so the guide never keeps a mid-animation frame.
            // One pending look: a new call replaces it instead of adding another timer.
            settleItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.reportNow() }
            }
            settleItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
        }

        private var settleItem: DispatchWorkItem?

        private func reportNow() {
            guard let id, let window else { return }
            if let old = reportedWindow, old != window.windowNumber {
                HelperAnchorRegistry.shared.remove(id, windowNumber: old)
            }
            let rect = convert(bounds, to: nil)
            if reportedWindow == window.windowNumber, rect == lastRect { return }
            reportedWindow = window.windowNumber
            lastRect = rect
            HelperAnchorRegistry.shared.update(id, HelperAnchorFrame(windowNumber: window.windowNumber,
                                                                     rectInWindow: rect))
        }

        func forget() {
            settleItem?.cancel()
            settleItem = nil
            if let scrollToken { NotificationCenter.default.removeObserver(scrollToken) }
            scrollToken = nil
            if let resizeToken { NotificationCenter.default.removeObserver(resizeToken) }
            resizeToken = nil
            guard let id, let old = reportedWindow else { return }
            HelperAnchorRegistry.shared.remove(id, windowNumber: old)
            reportedWindow = nil
            lastRect = nil
        }
    }
}
