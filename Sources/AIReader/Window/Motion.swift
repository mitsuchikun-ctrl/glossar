import AppKit
import SwiftUI

/// Reduce Motion in one place, readable from commands and models (no view environment needed).
enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Sidebar and similar panel changes.
    static var panel: Animation {
        reduce ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)
    }

    /// Quote card and small inline changes.
    static var quick: Animation {
        reduce ? .easeInOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)
    }
}
