import Foundation

// OWNER: Stage 7 Worker 4. The one file outside ReaderCore/Providers allowed to use the network (build.sh
// network_guard): a single GET to GitHub's latest-release API, no document data, only when the user asks.

public struct GitHubUpdateChecker: UpdateChecker {
    public static let endpoint = URL(string: "https://api.github.com/repos/mitsuchikun-ctrl/glossar/releases/latest")!

    let transport: any StreamTransport
    let appVersion: String

    /// `appVersion` only goes into the User-Agent ("Glossar/0.2"); nothing else identifies the user.
    public init(transport: any StreamTransport = URLSessionTransport(), appVersion: String = GitHubUpdateChecker.bundleVersion) {
        self.transport = transport
        self.appVersion = appVersion
    }

    /// The running app's CFBundleShortVersionString ("0" when missing, e.g. in tests).
    public static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    public func latestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("Glossar/\(appVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (status, body) = try await transport.data(request)
        guard status == 200 else { throw ReaderError.other("GitHub answered \(status)") }
        return try Self.decode(body)
    }

    /// Reads `tag_name` and `html_url`. Drafts and prereleases are never offered.
    static func decode(_ data: Data) throws -> ReleaseInfo {
        struct Payload: Decodable {
            var tag_name: String
            var html_url: String
            var draft: Bool?
            var prerelease: Bool?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let version = AppVersion.stripped(payload.tag_name)
        guard payload.draft != true, payload.prerelease != true, !version.isEmpty,
              let url = URL(string: payload.html_url), url.scheme == "https" else {
            throw ReaderError.other("No usable release")
        }
        return ReleaseInfo(version: version, pageURL: url)
    }
}
