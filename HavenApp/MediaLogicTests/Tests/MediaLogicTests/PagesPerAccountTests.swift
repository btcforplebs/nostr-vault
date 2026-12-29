import XCTest
@testable import MediaLogic

/// Pages that belong to one account, and forms that keep what was typed when a save fails.
final class PagesPerAccountTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testPagesLoadAgainForAnotherAccount() throws {
        for name in ["Recipe", "Marketplace", "Reels"] {
            let service = try source("Services/\(name)FeedService.swift")
            XCTAssertTrue(service.contains("activeAccountSwitches.sink { [weak self] _ in self?.accountSwitched() }"), name)
            XCTAssertTrue(service.contains("|| (followSetIsEmpty && !FeedService.shared.followedPubkeys.isEmpty)"), name)
            XCTAssertTrue(service.contains("loadedAccount = ConfigService.shared.activeAccountHexPubkey"), name)
        }
        let feed = try source("Views/Feed/FeedView+ModeFeeds.swift")
        for service in ["recipeService", "marketplaceService"] {
            XCTAssertTrue(feed.contains(".onReceive(TrustPathService.webChanged) { \(service).loadIfNeeded() }"), service)
            XCTAssertTrue(feed.contains(".onDisappear { \(service).pageHidden() }"), service)
        }
        let reels = try source("Views/ReelsFeedView.swift")
        XCTAssertTrue(reels.contains(".onReceive(TrustPathService.webChanged) { service.loadIfNeeded() }"))
        XCTAssertTrue(reels.contains("service.pageHidden()"))
    }

    func testAChosenCategorySurvivesARefresh() throws {
        for name in ["Recipe", "Marketplace"] {
            let service = try source("Services/\(name)FeedService.swift")
            let publish = try XCTUnwrap(service.range(of: "private func publish() {"))
            let finish = try XCTUnwrap(service.range(of: "private func finishLoading() {"))
            XCTAssertFalse(service[publish.upperBound..<finish.lowerBound].contains("selectedCategory = nil"), name)
            XCTAssertTrue(service[finish.upperBound...].contains("self.selectedCategory = nil"), name)
        }
    }

    func testDiscoverIgnoresTheLastAccountsAnswer() throws {
        let service = try source("Services/Feed/FeedService+ExtendedNetwork.swift")
        XCTAssertTrue(service.contains("guard account == ConfigService.shared.activeAccountHexPubkey else { return }"))
    }

    func testAPastedPostThatIsNowhereEndsTheSearch() throws {
        XCTAssertTrue(try source("Views/Search/SearchView+Search.swift").contains("feedService.fetchMissingNote(id: id, force: true)"))
        XCTAssertTrue(try source("Views/Search/SearchView.swift")
            .contains(".onReceive(feedService.$unavailableNoteIds) { endLookupIfMissing($0) }"))
    }

    func testAWebThatCouldNotBeReadIsAskedForAgain() throws {
        XCTAssertTrue(try source("Views/TrustWeb/TrustWebView+Actions.swift").contains("frames[pubkey]?.listFound != true"))
    }

    func testTypedTagsAndRelaysAreKept() throws {
        XCTAssertTrue(try source("Views/AddHashtagsField.swift").contains("if !saved { text = "))
        let picker = try source("Views/RelaysFeed/RelayPickerSheet.swift")
        let done = try XCTUnwrap(picker.range(of: "Button(\"Done\")"))
        let save = try XCTUnwrap(picker.range(of: "store.save(draft)"))
        XCTAssertTrue(picker[done.upperBound..<save.lowerBound].contains("guard pasteError == nil else { return }"))
    }
}
