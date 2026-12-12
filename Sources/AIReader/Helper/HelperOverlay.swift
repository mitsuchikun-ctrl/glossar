import AppKit
import SwiftUI

// OWNER: Stage 7 Worker 1 (Guide layer). Signatures from specs/stage7-interfaces.md §1.
//
// Mechanism: this view draws nothing itself. It only tells `GuideController` that its window is a Glossar window
// that carries the guide. The controller then draws the guide in two borderless child windows of the window that
// holds the current stop's anchor: a pointer layer that ignores the mouse (clicks pass straight through to the
// real controls) and a small label panel that is the only part that takes clicks. Child windows can draw over the
// toolbar, the Settings window and sheets, which a SwiftUI overlay inside the content could not.

/// The guide for one window: registers the window with the guide controller.
struct HelperOverlay: View {
    let model: HelperModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        GuideHostRegistrar(model: model)
            // The guide's Start opens Settings the SwiftUI way (showSettingsWindow: is ignored on current macOS).
            .onAppear { HelperModel.settingsOpener = { openSettings() } }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Applied once per window root (Step 0 did this for ReaderWindow and SettingsView in AIReaderApp).
    func helperOverlay(_ model: HelperModel) -> some View {
        background { HelperOverlay(model: model) }
    }
}

private struct GuideHostRegistrar: NSViewRepresentable {
    let model: HelperModel

    func makeNSView(context: Context) -> RegistrarView {
        let view = RegistrarView()
        view.model = model
        return view
    }

    func updateNSView(_ view: RegistrarView, context: Context) {
        view.model = model
    }

    final class RegistrarView: NSView {
        var model: HelperModel?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let window { GuideController.shared.unregister(window) }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Register after the window's first layout pass: attaching the guide's child panels while the
            // window is still sizing itself (Settings) loops AppKit's constraint pass.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    if let self, let window = self.window, let model = self.model {
                        GuideController.shared.register(window, model: model)
                    }
                }
            }
        }
    }
}
