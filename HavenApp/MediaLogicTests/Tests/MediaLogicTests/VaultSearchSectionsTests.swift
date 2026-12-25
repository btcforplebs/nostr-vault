import XCTest
@testable import MediaLogic

/// V-A11: the result sections are grouped once, in order, and say the same
/// as filtering every note per section.
final class VaultSearchSectionsTests: XCTestCase {
    func testGroupsMatchThePerSectionFilter() {
        let kinds = [1, 30023, 20, 1, 22, 9802, 34235, 30023]
        let items = kinds.enumerated().map { (id: $0.offset, kind: $0.element) }
        let groups = VaultSearchLogic.bySection(items, kind: \.kind)
        for section in VaultSearchLogic.Section.allCases {
            let filtered = items.filter { VaultSearchLogic.section(forKind: $0.kind) == section }.map(\.id)
            XCTAssertEqual(groups[section]?.map(\.id) ?? [], filtered, "\(section)")
        }
        XCTAssertEqual(groups[.notes]?.map(\.id), [0, 3, 5])
    }

    /// Search audit 4: what you liked lands later, under your own posts, and
    /// moves none of them.
    func testYourOwnPostsComeFirstAndDoNotMove() {
        typealias N = (id: String, at: Double)
        let mine: [N] = [("old", 1), ("new", 50)]
        let liked: [N] = [("l1", 10), ("l2", 99), ("new", 50)]
        let date: (N) -> Date = { Date(timeIntervalSince1970: $0.at) }
        let older: [N] = [("o1", 500), ("l1", 10)]
        func shown(_ groups: [[N]]) -> [String] {
            VaultSearchLogic.inGroups(groups, id: { $0.id }, createdAt: date).map(\.id)
        }
        XCTAssertEqual(shown([mine]), ["new", "old"])
        XCTAssertEqual(shown([mine, liked]), ["new", "old", "l2", "l1"])
        // An older one from a relay goes under them, even when it is newer.
        XCTAssertEqual(shown([mine, liked, older]), ["new", "old", "l2", "l1", "o1"])
    }

    func testOwnPostsLandWhileTheSearchGoesOn() {
        var state = VaultSearchLogic.QueryState()
        _ = state.typed("ab"); _ = state.started("ab")
        XCTAssertFalse(state.isReadingTheRest)
        XCTAssertTrue(state.landedOwn("ab"))
        XCTAssertEqual(state.status, .searching, "nothing found is not said yet")
        XCTAssertTrue(state.isReadingTheRest)
        XCTAssertEqual(state.resultsQuery, "ab")
        // Asked again before the rest came: not taken for a whole answer.
        XCTAssertEqual(state.typed("ab"), .run("ab"))
        XCTAssertTrue(state.landed("ab", as: .done))
        XCTAssertFalse(state.isReadingTheRest)
        // Late, or for an older query: dropped.
        XCTAssertFalse(state.landedOwn("ab"))
        _ = state.typed("abc"); _ = state.started("abc")
        XCTAssertFalse(state.landedOwn("ab"))
        XCTAssertFalse(state.isReadingTheRest)
    }

    func testHashtagsAndLinksStillFoundWithTheSharedRegexes() {
        XCTAssertEqual(VaultSearchLogic.hashtagsInText("a #Bitcoin and #nostr"), ["bitcoin", "nostr"])
        XCTAssertEqual(VaultSearchLogic.hashtagsInText("again #Zap"), ["zap"])
        let links = VaultSearchLogic.links(notes: [("a", "see https://x.y/a."), ("b", "and http://z.w/b")])
        XCTAssertEqual(links.map(\.url), ["https://x.y/a", "http://z.w/b"])
    }
}
