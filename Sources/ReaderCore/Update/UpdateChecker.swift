import Foundation

// OWNER: Stage 7 Worker 4 (Update check). Step-0 stubs: replace the bodies, keep the signatures
// (specs/stage7-interfaces.md §3). Pure logic, no network (the network side is GitHubUpdateChecker.swift).

/// The newest published release.
public struct ReleaseInfo: Sendable, Equatable {
    /// Without a leading "v", e.g. "0.3".
    public var version: String
    /// The release page, opened by Download.
    public var pageURL: URL

    public init(version: String, pageURL: URL) {
        self.version = version
        self.pageURL = pageURL
    }
}

public enum UpdateStatus: Sendable, Equatable {
    case upToDate
    case available(ReleaseInfo)
}

/// Asks for the newest release. Called only when the user clicks Check for Updates.
public protocol UpdateChecker: Sendable {
    func latestRelease() async throws -> ReleaseInfo
}

public enum AppVersion {
    /// Numeric dotted comparison ("0.10" > "0.9", "1.0" == "1", a leading "v" ignored). A part with no leading
    /// digits counts as 0; text after the digits ("3-beta") is ignored.
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = parts(lhs), right = parts(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// `.available` only when `latest.version` is newer than `current`.
    public static func status(current: String, latest: ReleaseInfo) -> UpdateStatus {
        compare(latest.version, current) == .orderedDescending ? .available(latest) : .upToDate
    }

    /// "v0.10.1" -> [0, 10, 1].
    static func parts(_ version: String) -> [Int] {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        return text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }

    /// The tag without a leading "v", e.g. "v0.3" -> "0.3".
    static func stripped(_ tag: String) -> String {
        var text = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        return text
    }
}
