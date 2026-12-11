import AppKit
import SwiftUI

/// Hands the hosting NSWindow to SwiftUI code and makes it a native tab (⌘T, drag a tab out, merge windows).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        /// Before the window is shown, so it joins the key window's tab group instead of opening apart.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if let newWindow {
                newWindow.tabbingMode = .preferred
                newWindow.tabbingIdentifier = "AIReaderDocument"
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
