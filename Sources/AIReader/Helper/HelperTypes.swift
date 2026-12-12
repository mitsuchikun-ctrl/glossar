import Foundation

// Shared types of the guide layer.

/// Controls the guide can point at. Each is tagged with `.helperAnchor(_:)` in the view that owns it.
enum HelperAnchorID: String, CaseIterable, Hashable, Sendable {
    // Document window
    case sidebarToggle        // toolbar AI Sidebar button (ReaderWindow)
    case documentPage         // the page area (ReaderWindow readyContent)
    case quoteCard            // quote card above the ask field (SidebarView)
    case askField             // "Ask about this…" field (SidebarView)
    case setUpAILink          // Set up AI link in the sidebar's no-model line (SidebarView)
    // Settings → Model
    case settingsSetUpAI      // Set up AI button at the top of the Model tab
    case settingsConnectWith  // API | AI Bot | Local model picker
    case settingsAddAIBot     // "Add AI Bot" button
    case settingsBotModel     // model picker of the bot in use
    // Settings → General
    case settingsStartHelper  // "Restart User Guide" button (General tab)
    case settingsCheckUpdates // "Check for Updates" (inside UpdateRow)
    // Setup happens on the real Settings page
    case addBotFound          // "Found on this Mac: X — Use" row in the Add AI Bot sheet
    case addBotPlanList       // "Which AI plan do you pay for?" list in the Add AI Bot sheet
    case addBotConnect        // Connect button in the Add AI Bot sheet
    case settingsLocalCheck   // "Is this Mac suitable?" card in the Local model section
    case settingsGetLMStudio  // Get LM Studio button in the Local model section
    case settingsLocalModel   // model picker in the Local model section
    case settingsAPIKey       // API key field in the API section
}

/// What makes a stop move on by itself (the real action happened).
enum HelperEvent: Hashable, Sendable {
    case documentOpened
    case aiConnected
    case settingsOpened
    case textSelected
    case sidebarOpened
    case questionAsked
    // Posted by the Settings / Add AI Bot code through HelperModel.shared.notify(_:)
    case connectChoiceShown   // the user picked a section in Connect with (any of API / AI Bot / Local model)
    case addBotOpened         // the Add AI Bot sheet appeared
    case addBotClosed         // the Add AI Bot sheet closed (Cancel, Done or Use)
    case planChosen           // a plan was picked in the Add AI Bot sheet
    case settingsClosed       // the Settings window closed
}

/// The helper's own content shown inside the guide label under the instruction (drawn by `HelperStepContentView`).
enum HelperStopContent: Hashable, Sendable {
    case none
    /// Welcome: the Start button.
    case recommendation
    /// Connect run: the "no AI yet" stop confirmation.
    case connecting
}

/// One stop of the tour. `instruction` and `tip` are already in the app language: build them with
/// `L10n.tr("literal")` so scripts/check_l10n.py sees every key (no dynamic keys).
struct HelperStop: Identifiable, Equatable {
    let id: String
    /// Where the pointer glides; nil = the label sits centred in the front Glossar window, no pointer or ring.
    var anchor: HelperAnchorID?
    /// One plain instruction, at most 12 words (spec §0).
    var instruction: String
    /// One plain tip, or empty.
    var tip: String
    var content: HelperStopContent = .none
    /// The stop moves on when this happens; nil = moves on only by the helper's own buttons.
    var advancesOn: HelperEvent?
    /// Already done today (shows ✓ and is skipped when the helper is started again).
    var isDone = false
}

/// Why the helper started (changes only the first stop's wording).
enum HelperStartReason: Hashable, Sendable {
    case firstLaunch
    case settingsSetUpAI
    case settingsStartAgain
}

/// What the Add AI Bot window shows right now, so the guide's words match it (U28, U32).
enum AddBotGuideState: Equatable {
    case none
    case typedNew(String)      // a name Glossar doesn't know is typed: "Set Up" is the button
    case settingUp(String)     // Set Up is looking / trying
    case works(String)         // "X works. [Use]"
    case noWay(String)         // found but couldn't talk to it: Try Again
}
