import AppKit
import ReaderCore
import SwiftUI

/// General: "Glossar <version>" + Send Feedback… + Check for Updates, then "You have the latest version." or
/// "Glossar X is available." + Download (opens the release page). Checks only when clicked.
struct UpdateRow: View {
    private enum Phase: Equatable {
        case idle, checking, upToDate, available(ReleaseInfo), failed
    }

    @State private var phase: Phase = .idle
    var checker: any UpdateChecker = GitHubUpdateChecker()

    private var currentVersion: String { GitHubUpdateChecker.bundleVersion }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.tr("Glossar %@", currentVersion))
                Spacer()
                if phase == .checking { ProgressView().controlSize(.small) }
                Button(L10n.tr("Send Feedback\u{2026}")) {
                    NSWorkspace.shared.open(FeedbackLink.url(appVersion: currentVersion))
                }
                .quietAction()
                Button(L10n.tr("Check for Updates")) { check() }
                    .quietAction()
                    .disabled(phase == .checking)
            }
            switch phase {
            case .upToDate:
                Text("\u{2713} " + L10n.tr("You have the latest version.")).font(.callout).foregroundStyle(.secondary)
            case .available(let release):
                ActionBlock(message: L10n.tr("Glossar %@ is available.", release.version)) {
                    Button(L10n.tr("Download")) { NSWorkspace.shared.open(release.pageURL) }.buttonStyle(.primaryAction)
                }
            case .failed:
                Text(L10n.tr("Couldn\u{2019}t check for updates. Try again later.")).font(.callout).foregroundStyle(.secondary)
            case .idle, .checking:
                EmptyView()
            }
        }
    }

    private func check() {
        phase = .checking
        let current = currentVersion
        let checker = checker
        Task {
            do {
                let latest = try await checker.latestRelease()
                phase = switch AppVersion.status(current: current, latest: latest) {
                case .upToDate: .upToDate
                case .available(let release): .available(release)
                }
            } catch {
                phase = .failed
            }
        }
    }
}
