import Foundation

/// "Send Feedback…" opens GitHub's new-issue page with the feedback form. Only the two versions are filled in
/// (field id `version`); nothing else about the user or the document is attached, and the user sends it themselves.
public enum FeedbackLink {
    public static let issuesPage = "https://github.com/mitsuchikun-ctrl/glossar/issues/new"
    /// The form file in `.github/ISSUE_TEMPLATE/`.
    public static let template = "feedback.yml"
    /// The form's "Version" field id.
    public static let versionField = "version"

    /// The pre-filled value, e.g. "Glossar 0.4, macOS 27.3".
    public static func versionLine(appVersion: String, system: OperatingSystemVersion) -> String {
        var os = "\(system.majorVersion).\(system.minorVersion)"
        if system.patchVersion > 0 { os += ".\(system.patchVersion)" }
        return "Glossar \(appVersion), macOS \(os)"
    }

    public static func url(appVersion: String, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL {
        var parts = URLComponents(string: issuesPage)!
        parts.queryItems = [
            URLQueryItem(name: "template", value: template),
            URLQueryItem(name: versionField, value: versionLine(appVersion: appVersion, system: system)),
        ]
        return parts.url!
    }
}
