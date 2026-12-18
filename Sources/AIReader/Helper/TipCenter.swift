import Foundation
import Observation

// One-time tips. Each tip shows once, at the moment it helps, through the same
// guide label and ring (one tool per job). Never during a guide, at most one at a time, a small ✕, and it closes by
// itself when the user does the thing (or after a while). Settings → General → Show tips turns them off.

/// The six tips. Every string is a literal so scripts/check_l10n.py can check it.
enum GuideTip: String, CaseIterable, Sendable {
    case firstAnswer, firstPin, firstBilingual, scannedFile, firstBox, longChat

    /// What makes the tip appear.
    var trigger: HelperEvent {
        switch self {
        case .firstAnswer: .answerShown
        case .firstPin: .answerPinned
        case .firstBilingual: .bilingualShown
        case .scannedFile: .scannedDocumentOpened
        case .firstBox: .boxDrawn
        case .longChat: .chatGrewLong
        }
    }

    /// The user doing the thing closes the tip (nil: it closes after a while).
    var closesOn: HelperEvent? {
        switch self {
        case .firstAnswer: .answerPinned
        case .firstBox: .questionAsked
        case .firstPin, .firstBilingual, .scannedFile, .longChat: nil
        }
    }

    var anchor: HelperAnchorID? {
        switch self {
        case .firstAnswer: .pinButton
        case .firstPin: .notesToggle
        case .firstBilingual: .bilingualLayout
        case .scannedFile: nil
        case .firstBox: .boxAskCard
        case .longChat: .roleMenu
        }
    }

    var text: String {
        switch self {
        case .firstAnswer: L10n.tr("Click the pin to save this.")
        case .firstPin: L10n.tr("Saved. Notes are here.")
        case .firstBilingual: L10n.tr("Side by side is here.")
        case .scannedFile: L10n.tr("Reading the scanned pages\u{2026}")
        case .firstBox: L10n.tr("Type your question here.")
        case .longChat: L10n.tr("Clear Chat is in this menu.")
        }
    }

    /// How long a tip stays when the user doesn't react.
    var lingers: Duration { closesOn == nil ? .seconds(10) : .seconds(20) }
}

@MainActor @Observable
final class TipCenter {
    static let shared = TipCenter()

    static let enabledKey = "showTips"
    static let seenKey = "seenTips"

    /// Settings → General → Show tips. Under `--demo` nothing is written.
    var isEnabled: Bool {
        didSet {
            if !LaunchOptions.isDemo { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
            if !isEnabled { dismiss() }
        }
    }

    /// The tip on screen, if any.
    private(set) var current: GuideTip?

    @ObservationIgnored private var seen: Set<String>
    @ObservationIgnored private var closeTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = LaunchOptions.isDemo ? true : (defaults.object(forKey: Self.enabledKey) as? Bool ?? true)
        seen = LaunchOptions.isDemo ? [] : Set(defaults.stringArray(forKey: Self.seenKey) ?? [])
    }

    /// The tip as a guide stop (the label and ring draw it).
    var stop: HelperStop? {
        current.map { HelperStop(id: "tip.\($0.rawValue)", anchor: $0.anchor, instruction: $0.text, tip: "") }
    }

    /// Called for every helper event: closes a tip whose thing was done, and opens the one this event triggers.
    func handle(_ event: HelperEvent) {
        if let current, current.closesOn == event { dismiss() }
        guard isEnabled, current == nil, !HelperModel.shared.isRunning,
              let tip = GuideTip.allCases.first(where: { $0.trigger == event }),
              !seen.contains(tip.rawValue) else { return }
        seen.insert(tip.rawValue)
        if !LaunchOptions.isDemo { UserDefaults.standard.set(seen.sorted(), forKey: Self.seenKey) }
        current = tip
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: tip.lingers)
            guard !Task.isCancelled, let self, self.current == tip else { return }
            self.dismiss()
        }
    }

    /// The ✕, or the thing was done, or the time is up.
    func dismiss() {
        closeTask?.cancel()
        current = nil
    }

    /// A guide starts while a tip is on screen: the tip steps aside and may come back another time.
    func cancelPending() {
        guard let tip = current else { return }
        seen.remove(tip.rawValue)
        if !LaunchOptions.isDemo { UserDefaults.standard.set(seen.sorted(), forKey: Self.seenKey) }
        dismiss()
    }
}
