import XCTest
@testable import MediaLogic

/// The feed picker lists at most six starred feeds plus "More feeds"
/// (Logen 2026-12-09). Same six defaults on web and Android.
final class FeedPickerStarredTests: XCTestCase {
    private let defaults = ["following", "discovery", "global", "popular", "catchUp", "media", "reels", "live", "polls"]
    private let defaultStarred = ["following", "discovery", "popular", "media", "reels", "live"]

    private func starred(_ stored: [String]?, order: [String] = [], hidden: [String] = []) -> [String] {
        FeedMenuOrder.starred(stored: stored, order: order, legacyHidden: hidden, defaults: defaults,
                              defaultStarred: defaultStarred, pinned: "following")
    }

    func testDefaultSixAreTheAgreedFeeds() {
        XCTAssertEqual(FeedMode.defaultStarred, [.following, .discovery, .popular, .media, .reels, .live])
        XCTAssertEqual(FeedMode.defaultStarred.map(\.displayName),
                       ["Following", "Discover", "Popular", "Media", "diVines", "Live"])
        XCTAssertEqual(FeedMenuOrder.starredCap, 6)
    }

    func testFreshInstallGetsDefaultsInOrder() {
        XCTAssertEqual(starred(nil), defaultStarred)
        XCTAssertEqual(FeedMode.menuModes(order: "", hidden: "", starred: nil), FeedMode.defaultStarred)
    }

    func testCatchUpIsUnderMoreByDefault() {
        XCTAssertFalse(FeedMode.menuModes(order: "", hidden: "", starred: nil).contains(.catchUp))
        XCTAssertTrue(FeedMode.menuOrder("").contains(.catchUp))
    }

    func testEditedLegacyPickerKeepsFirstSixShown() {
        // Hid Discovery and Global in the old show/hide editor: the first six
        // still shown carry over, Catch Up included.
        XCTAssertEqual(starred(nil, hidden: ["discovery", "global"]),
                       ["following", "popular", "catchUp", "media", "reels", "live"])
        // Reordered only: first six of their order (feeds missing from the
        // saved order go in after their default predecessor).
        XCTAssertEqual(starred(nil, order: ["polls", "following", "global"]),
                       ["polls", "following", "discovery", "global", "popular", "catchUp"])
    }

    func testLegacyPickerWithFewerThanSixKeepsThemAll() {
        XCTAssertEqual(starred(nil, hidden: ["discovery", "global", "popular", "catchUp", "media", "reels"]),
                       ["following", "live", "polls"])
    }

    func testSavedStarredWinsOverLegacyAndFollowsOrder() {
        XCTAssertEqual(starred(["polls", "global"], order: ["global", "polls", "following"], hidden: ["global"]),
                       ["global", "polls", "following"])
    }

    func testFollowingIsAlwaysStarred() {
        XCTAssertEqual(starred([]), ["following"])
    }

    func testOverCapIsTrimmedKeepingFollowing() {
        let all = defaults
        let out = starred(all, order: ["polls", "live", "reels", "media", "catchUp", "popular", "global", "discovery", "following"])
        XCTAssertEqual(out.count, 6)
        XCTAssertTrue(out.contains("following"))
        XCTAssertEqual(out, ["polls", "live", "reels", "media", "catchUp", "following"])
    }

    func testUnknownStoredValuesAreDropped() {
        XCTAssertEqual(starred(["gone", "media"]), ["following", "media"])
    }
}
