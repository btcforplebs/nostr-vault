import XCTest
@testable import MediaLogic

/// The feed picker lists at most ten starred feeds plus "More feeds"
/// (Logen 2026-12-09, raised from six fa5006a0). By person is starred like a feed.
final class FeedPickerStarredTests: XCTestCase {
    private let defaults = ["following", "discovery", "global", "popular", "catchUp", "media", "reels", "live", "polls"]
    private let defaultStarred = ["following", "discovery", "popular", "media", "reels", "live"]

    private func starred(_ stored: [String]?, order: [String] = [], hidden: [String] = []) -> [String] {
        // Cap 6 here: these check the trimming rules on a short list.
        FeedMenuOrder.starred(stored: stored, order: order, legacyHidden: hidden, defaults: defaults,
                              defaultStarred: defaultStarred, pinned: "following", cap: 6)
    }

    func testDefaultsAreTheAgreedSixAsOnAndroidAndWeb() {
        XCTAssertEqual(FeedMenuEntry.defaultStarred,
                       [.feed(.following), .feed(.discovery), .feed(.popular), .feed(.media), .feed(.reels), .feed(.live)])
        XCTAssertEqual(FeedMenuEntry.defaultStarred.map(\.displayName),
                       ["Following", "Discover", "Popular", "Media", "diVines", "Live"])
        // By person is still in the full list, right after Following.
        XCTAssertTrue(FeedMenuEntry.menuOrder("").contains(.byPerson))
    }

    func testCapIsTen() {
        XCTAssertEqual(FeedMenuOrder.starredCap, 10)
    }

    func testFreshInstallGetsDefaultsInOrder() {
        XCTAssertEqual(starred(nil), defaultStarred)
        XCTAssertEqual(FeedMenuEntry.starred(order: "", hidden: "", starred: nil), FeedMenuEntry.defaultStarred)
    }

    func testCatchUpIsUnderMoreByDefault() {
        XCTAssertFalse(FeedMenuEntry.starred(order: "", hidden: "", starred: nil).contains(.feed(.catchUp)))
        XCTAssertTrue(FeedMenuEntry.menuOrder("").contains(.feed(.catchUp)))
    }

    // MARK: By person as a feed entry

    func testByPersonSitsAfterFollowingInDefaultOrder() {
        let order = FeedMenuEntry.menuOrder("")
        XCTAssertEqual(Array(order.prefix(3)), [.feed(.following), .byPerson, .feed(.discovery)])
        XCTAssertEqual(order.count, FeedMode.allCases.count + 1)
    }

    func testByPersonCanBeUnstarred() {
        let out = FeedMenuEntry.starred(order: "", hidden: "", starred: "Following,Discovery")
        XCTAssertEqual(out, [.feed(.following), .feed(.discovery)])
        XCTAssertFalse(out.contains(.byPerson))
    }

    func testByPersonCanBeStarredAndMoved() {
        // Saved order put By person last; starred keeps that order.
        let order = FeedMenuOrder.encode(FeedMenuEntry.allCases.map(\.rawValue).filter { $0 != "byPerson" } + ["byPerson"])
        let out = FeedMenuEntry.starred(order: order, hidden: "", starred: "byPerson,Polls")
        XCTAssertEqual(out, [.feed(.following), .feed(.polls), .byPerson])
    }

    func testOldSavedOrderWithoutByPersonPutsItAfterFollowing() {
        let order = FeedMenuEntry.menuOrder("Polls,Following,Global")
        let following = order.firstIndex(of: .feed(.following))!
        XCTAssertEqual(order[following + 1], .byPerson)
        XCTAssertEqual(order.filter { $0 == .byPerson }.count, 1)
    }

    func testListSavedBeforeByPersonKeepsByPersonStarred() {
        // Saved under the old key, when By person was always listed.
        let out = FeedMenuEntry.starred(order: "", hidden: "", starred: nil, legacyStarred: "Following,Polls")
        XCTAssertEqual(out, [.feed(.following), .byPerson, .feed(.polls)])
    }

    func testNewListWinsOverOldOne() {
        let out = FeedMenuEntry.starred(order: "", hidden: "", starred: "Following", legacyStarred: "Following,Polls")
        XCTAssertEqual(out, [.feed(.following)])
    }

    func testTenFitAndEleventhIsTrimmed() {
        let all = FeedMenuEntry.allCases.map(\.rawValue)
        let out = FeedMenuEntry.starred(order: "", hidden: "", starred: FeedMenuOrder.encode(all))
        XCTAssertEqual(out.count, 10)
        XCTAssertEqual(out.first, .feed(.following))
        XCTAssertEqual(out, Array(FeedMenuEntry.allCases.prefix(10)))
    }

    func testEntryRawValuesRoundTrip() {
        for entry in FeedMenuEntry.allCases {
            XCTAssertEqual(FeedMenuEntry(rawValue: entry.rawValue), entry)
        }
        XCTAssertNil(FeedMenuEntry(rawValue: "gone"))
        XCTAssertEqual(FeedMenuEntry.byPersonRaw, "byPerson")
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
