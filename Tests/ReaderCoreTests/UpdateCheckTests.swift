import Foundation
import Testing
@testable import ReaderCore

// Fixtures are written in GitHub's documented release format; no real network is used.

private final class RecordingTransport: StreamTransport, @unchecked Sendable {
    // Safe: written once by `data`, read after the awaited call returns.
    var status: Int
    var body: String
    var failure: URLError?
    private(set) var request: URLRequest?

    init(status: Int = 200, body: String = "", failure: URLError? = nil) {
        self.status = status
        self.body = body
        self.failure = failure
    }

    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        throw URLError(.unsupportedURL)
    }

    func data(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        self.request = request
        if let failure { throw failure }
        return (status, Data(body.utf8))
    }
}

private func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> String {
    """
    {"id": 1, "tag_name": "\(tag)", "name": "Glossar", "draft": \(draft), "prerelease": \(prerelease),
     "html_url": "https://github.com/mitsuchikun-ctrl/glossar/releases/tag/\(tag)", "assets": []}
    """
}

@Suite struct UpdateCheckTests {
    @Test func versionCompare() {
        #expect(AppVersion.compare("0.10", "0.9") == .orderedDescending)
        #expect(AppVersion.compare("0.2", "0.10") == .orderedAscending)
        #expect(AppVersion.compare("1.0", "0.10") == .orderedDescending)
        #expect(AppVersion.compare("v1", "1.0") == .orderedSame)
        #expect(AppVersion.compare("1.0.0", "1") == .orderedSame)
        #expect(AppVersion.compare("1.0.1", "1") == .orderedDescending)
        #expect(AppVersion.compare("V0.3", "0.2") == .orderedDescending)
    }

    @Test func statusOnlyOffersNewer() throws {
        let url = try #require(URL(string: "https://example.com/r"))
        #expect(AppVersion.status(current: "0.2", latest: ReleaseInfo(version: "0.2", pageURL: url)) == .upToDate)
        #expect(AppVersion.status(current: "0.3", latest: ReleaseInfo(version: "0.2", pageURL: url)) == .upToDate)
        let newer = ReleaseInfo(version: "0.10", pageURL: url)
        #expect(AppVersion.status(current: "0.9", latest: newer) == .available(newer))
    }

    @Test func decodesLatestRelease() async throws {
        let transport = RecordingTransport(body: release("v0.3"))
        let checker = GitHubUpdateChecker(transport: transport, appVersion: "0.2")
        let info = try await checker.latestRelease()
        #expect(info.version == "0.3")
        #expect(info.pageURL.absoluteString == "https://github.com/mitsuchikun-ctrl/glossar/releases/tag/v0.3")
        let request = try #require(transport.request)
        #expect(request.url == GitHubUpdateChecker.endpoint)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Glossar/0.2")
        #expect(request.httpBody == nil)
        #expect(request.timeoutInterval <= 15)
    }

    @Test func draftsAndPrereleasesAreNotOffered() async {
        for body in [release("v0.9", draft: true), release("v0.9", prerelease: true)] {
            let checker = GitHubUpdateChecker(transport: RecordingTransport(body: body), appVersion: "0.2")
            await #expect(throws: ReaderError.self) { try await checker.latestRelease() }
        }
    }

    @Test func badAnswersThrow() async {
        let cases: [RecordingTransport] = [
            RecordingTransport(status: 404, body: "{\"message\": \"Not Found\"}"),
            RecordingTransport(status: 403, body: ""),
            RecordingTransport(body: "not json"),
            RecordingTransport(body: "{\"tag_name\": \"v1\"}"),
            RecordingTransport(failure: URLError(.notConnectedToInternet)),
        ]
        for transport in cases {
            let checker = GitHubUpdateChecker(transport: transport, appVersion: "0.2")
            await #expect(throws: (any Error).self) { try await checker.latestRelease() }
        }
    }
}
