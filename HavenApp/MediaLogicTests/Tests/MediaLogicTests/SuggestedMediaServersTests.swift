import XCTest
@testable import MediaLogic

/// Media Servers › Suggested hides a server once the user has it, however
/// they typed it, and never offers one the app would skip.
final class SuggestedMediaServersTests: XCTestCase {

    func testEmptyListShowsEverySuggestion() {
        XCTAssertEqual(SuggestedMediaServers.notYetAdded([]), SuggestedMediaServers.all)
    }

    func testAddedServerIsHiddenEvenWithSlashOrCase() {
        let left = SuggestedMediaServers.notYetAdded(["https://Blossom.Primal.net/"])
        XCTAssertFalse(left.map(\.host).contains("blossom.primal.net"))
        XCTAssertEqual(left.count, SuggestedMediaServers.all.count - 1)
    }

    /// The app uploads a typed nostr.build address to blossom.nostr.build.
    func testTypedNostrBuildHidesBlossomNostrBuild() {
        let left = SuggestedMediaServers.notYetAdded(["https://nostr.build"])
        XCTAssertFalse(left.map(\.host).contains("blossom.nostr.build"))
    }

    func testOtherServersDoNotHideSuggestions() {
        let left = SuggestedMediaServers.notYetAdded(["https://cdn.example.com", "https://nostr.band"])
        XCTAssertEqual(left, SuggestedMediaServers.all)
    }

    /// It says it stored a photo and keeps nothing (2026-12-25).
    func testNostrMediaIsNotSuggested() {
        XCTAssertFalse(SuggestedMediaServers.all.map(\.host).contains("nostr.media"))
    }

    /// Azzamo has no free tier (2026-12-25).
    func testAzzamoIsPaidOnly() {
        let azzamo = SuggestedMediaServers.all.first { $0.host == "blossom.azzamo.media" }
        XCTAssertEqual(azzamo?.note, "Paid only · from $3 a month")
    }

    func testEverySuggestionIsAnHttpsServerTheAppUploadsTo() {
        XCTAssertFalse(SuggestedMediaServers.all.isEmpty)
        for server in SuggestedMediaServers.all {
            XCTAssertTrue(server.url.hasPrefix("https://"), server.url)
            XCTAssertFalse(server.url.hasSuffix("/"), server.url)
            XCTAssertEqual(HavenConfig.blossomUploadServer(server.url), server.url)
            XCTAssertFalse(HavenConfig.defunctMirrorHosts.contains(server.host), server.url)
            XCTAssertFalse(server.note.isEmpty, server.url)
        }
        XCTAssertEqual(Set(SuggestedMediaServers.all.map(\.host)).count, SuggestedMediaServers.all.count)
    }
}
