import Foundation
import Testing
@testable import DiptychCore

@Suite("Check for Updates")
struct UpdateCheckTests {
    private let release = UpdateCheck.Release(version: "1.5.0",
                                              pageURL: URL(string: "https://github.com/JaseMK/diptych/releases/tag/v1.5.0")!)

    // MARK: Comparing versions

    @Test func comparesNumericallyNotAsText() {
        #expect(UpdateCheck.compareVersions("1.9.0", "1.10.0") == .orderedAscending)
        #expect(UpdateCheck.compareVersions("2.0", "1.99.99") == .orderedDescending)
    }

    @Test func missingPartsCountAsZero() {
        #expect(UpdateCheck.compareVersions("1.5", "1.5.0") == .orderedSame)
        #expect(UpdateCheck.compareVersions("1.5", "1.5.1") == .orderedAscending)
    }

    @Test func leadingVAndSuffixesAreIgnored() {
        #expect(UpdateCheck.compareVersions("v1.5.0", "1.5.0") == .orderedSame)
        #expect(UpdateCheck.compareVersions("1.6.0-beta", "1.6.0") == .orderedSame)
        #expect(UpdateCheck.compareVersions("1.5.0 (3)", "1.5.0") == .orderedSame)
    }

    // MARK: Outcome

    @Test func olderRunningVersionHasAnUpdate() {
        #expect(UpdateCheck.outcome(currentVersion: "1.4.2", latest: release) == .updateAvailable(release))
    }

    @Test func sameVersionIsUpToDate() {
        #expect(UpdateCheck.outcome(currentVersion: "1.5.0", latest: release) == .upToDate)
    }

    @Test func newerRunningVersionIsADevelopmentBuild() {
        #expect(UpdateCheck.outcome(currentVersion: "1.6.0", latest: release) == .newerThanLatest(release))
    }

    // MARK: GitHub's reply

    @Test func readsTagAndPageFromGitHubsReply() throws {
        let json = """
        {"url": "https://api.github.com/repos/JaseMK/diptych/releases/1", "tag_name": "v1.5.0",
         "name": "Diptych 1.5.0", "html_url": "https://github.com/JaseMK/diptych/releases/tag/v1.5.0",
         "draft": false, "prerelease": false, "assets": []}
        """
        #expect(try UpdateCheck.parseLatestRelease(Data(json.utf8)) == release)
    }

    @Test func rejectsRepliesThatAreNotARelease() {
        // GitHub's reply when a repository has no releases, or when the API rate limit is hit.
        let notFound = #"{"message": "Not Found", "documentation_url": "https://docs.github.com/rest"}"#
        #expect(throws: UpdateCheck.ParseError.notARelease) { try UpdateCheck.parseLatestRelease(Data(notFound.utf8)) }
        let badTag = #"{"tag_name": "latest", "html_url": "https://github.com/JaseMK/diptych/releases/tag/latest"}"#
        #expect(throws: UpdateCheck.ParseError.notARelease) { try UpdateCheck.parseLatestRelease(Data(badTag.utf8)) }
        #expect(throws: UpdateCheck.ParseError.notARelease) { try UpdateCheck.parseLatestRelease(Data("<html>".utf8)) }
    }

    @Test func normalizesTags() {
        #expect(UpdateCheck.normalizedVersion("v1.5.0") == "1.5.0")
        #expect(UpdateCheck.normalizedVersion("1.5.0") == "1.5.0")
        #expect(UpdateCheck.normalizedVersion("nightly") == nil)
    }
}
