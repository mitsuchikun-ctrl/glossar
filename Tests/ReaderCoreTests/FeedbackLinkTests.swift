import Foundation
import Testing
@testable import ReaderCore

@Suite struct FeedbackLinkTests {
    @Test func linkOpensTheFeedbackFormWithOnlyTheVersions() throws {
        let url = FeedbackLink.url(appVersion: "0.4", system: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.host == "github.com")
        #expect(parts.path == "/mitsuchikun-ctrl/glossar/issues/new")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == ["template": "feedback.yml", "version": "Glossar 0.4, macOS 27.3"])
        #expect(!url.absoluteString.contains(" "))
    }

    @Test func patchVersionIsShownOnlyWhenSet() {
        let line = FeedbackLink.versionLine(appVersion: "0.4", system: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 1))
        #expect(line == "Glossar 0.4, macOS 15.2.1")
    }
}
