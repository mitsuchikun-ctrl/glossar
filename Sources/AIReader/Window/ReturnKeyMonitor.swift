import AppKit

/// Return in the composer sends (with or without a quote); Shift-Return inserts a newline. SwiftUI's
/// `onKeyPress` isn't reliable for a multi-line field, so this watches the field editor's key events,
/// keeping the IME guard: while composing (marked text) Return commits the candidate instead.
@MainActor
final class ReturnKeyMonitor {
    private var monitor: Any?
    /// True while the composer has focus (set by the sidebar).
    var isActive = false

    /// `send` runs on a plain Return in the field editor of `window`.
    func start(window: @escaping () -> NSWindow?, send: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard MainActor.assumeIsolated({ self?.isActive == true }), event.keyCode == 36 || event.keyCode == 76,
                  let win = window(), event.window === win,
                  let editor = win.firstResponder as? NSTextView, editor.isFieldEditor,
                  !editor.hasMarkedText() else { return event }
            if event.modifierFlags.contains(.shift) {
                editor.insertNewlineIgnoringFieldEditor(nil)
            } else {
                MainActor.assumeIsolated { send() }
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
