import XCTest
@testable import MediaLogic

/// The Groups feed: which relay, which feeds it has, which posts wait.
final class GroupsFeedTests: XCTestCase {
    private let a = "wss://a.example", b = "wss://b.example"
    private let popular = RelayFeed(kind: .popular, path: "/popular", name: nil, readers: .anyone)

    // MARK: Which relay

    func testReopensOnTheLastRelayAndFeed() throws {
        var places = GroupsFeedPlaces()
        places.open(a, at: .tab(.media), now: 1)
        places.open(b, now: 2)
        places.open(a, now: 3)
        let back = try JSONDecoder().decode(GroupsFeedPlaces.self, from: JSONEncoder().encode(places))
        XCTAssertEqual(back.current(joined: [b, a]), a)
        XCTAssertEqual(back.spot(a, tabs: [.notes, .media]), .tab(.media))
        XCTAssertEqual(back.spot(b, tabs: [.notes]), .tab(.notes))
    }

    func testTheSavedRelayShowsBeforeYourListIsIn() {
        var places = GroupsFeedPlaces()
        XCTAssertNil(places.current(joined: nil))
        places.open(a, now: 1)
        XCTAssertEqual(places.current(joined: nil), a)
        // Left since: the first of the rest, or none.
        XCTAssertEqual(places.current(joined: [b]), b)
        XCTAssertNil(places.current(joined: []))
    }

    func testAFeedTheRelayNoLongerHasFallsBackToItsFirst() {
        var places = GroupsFeedPlaces()
        places.open(a, at: .tab(.voice), now: 1)
        XCTAssertEqual(places.spot(a, tabs: [.notes, .live]), .tab(.notes))
        places.open(a, at: .feed(popular), now: 2)
        XCTAssertEqual(places.spot(a, tabs: [.notes]), .feed(popular))
        XCTAssertEqual(places.spot(a, tabs: [.notes]).address(on: a), a + "/popular")
        XCTAssertEqual(GroupsFeedSpot.tab(.media).address(on: a), a)
    }

    func testOldRelaysAreForgotten() {
        var places = GroupsFeedPlaces()
        for i in 0..<60 { places.open("wss://r\(i).example", now: i) }
        XCTAssertEqual(places.known.count, GroupsFeedPlaces.cap)
        XCTAssertNil(places.known["wss://r0.example"])
        XCTAssertNotNil(places.known["wss://r59.example"])
    }

    // MARK: The row

    func testTheRowShowsOnlyWhatTheRelayHas() {
        var places = GroupsFeedPlaces()
        XCTAssertEqual(places.tabs(a, streams: false), [.notes])
        places.open(a, now: 1)
        places.found(notes: true, media: false, complete: false, on: a)
        XCTAssertEqual(places.tabs(a, streams: true), [.notes, .live])
        places.found(notes: true, media: true, complete: false, on: a)
        places.voice(true, on: a)
        XCTAssertEqual(places.tabs(a, streams: true), [.notes, .media, .live, .voice])
        // Remembered for the next open, and gone when the last room is.
        places.voice(false, on: a)
        XCTAssertEqual(places.tabs(a, streams: false), [.notes, .media])
    }

    func testNotesGoesOnlyWhenTheWholeRelayHasNone() {
        var places = GroupsFeedPlaces()
        places.open(a, now: 1)
        places.voice(true, on: a)
        places.found(notes: false, media: false, complete: false, on: a)
        XCTAssertEqual(places.tabs(a, streams: false), [.notes, .voice])
        places.found(notes: false, media: false, complete: true, on: a)
        XCTAssertEqual(places.tabs(a, streams: false), [.voice])
        // With nothing at all there is still something to open.
        places.voice(false, on: a)
        XCTAssertEqual(places.tabs(a, streams: false), [.notes])
        // Its first note brings the button back.
        places.voice(true, on: a)
        places.found(notes: true, media: false, complete: false, on: a)
        XCTAssertEqual(places.tabs(a, streams: false), [.notes, .voice])
    }

    func testMoreListsOnlyFeedsAnyoneMayRead() {
        let inside = RelayFeed(kind: .internal, path: "/internal", name: nil, readers: .members)
        let unsure = RelayFeed(kind: .inbox, path: "/inbox", name: nil, readers: nil)
        XCTAssertEqual(GroupsFeedMenu.feeds(RelayPageAnswer(services: [], feeds: [unsure, popular, inside])), [popular])
        XCTAssertEqual(GroupsFeedMenu.feeds(nil), [])
    }

    // MARK: Posts

    func testGroupMessagesStayOutOfTheFeed() {
        XCTAssertTrue(GroupsFeedRules.isGroupContent([["p", "x"], ["h", "garden"]]))
        XCTAssertFalse(GroupsFeedRules.isGroupContent([["h"], ["t", "garden"]]))
    }

    func testSavedPostsGoWhenAWholePageOfNewOnesCame() {
        XCTAssertTrue(GroupsFeedRules.leavesHole(received: 100, overlapped: false))
        XCTAssertFalse(GroupsFeedRules.leavesHole(received: 100, overlapped: true))
        XCTAssertFalse(GroupsFeedRules.leavesHole(received: 12, overlapped: false))
    }

    func testNewPostsWaitWhileYouReadFurtherDown() {
        XCTAssertEqual(GroupsFeedRules.waiting(["n2", "n1", "x", "y"], showing: "x", atTop: false), 2)
        XCTAssertEqual(GroupsFeedRules.waiting(["n2", "n1", "x", "y"], showing: "x", atTop: true), 0)
        // The one on top went (blocked, deleted): nothing to hold on to.
        XCTAssertEqual(GroupsFeedRules.waiting(["n1", "y"], showing: "x", atTop: false), 0)
        XCTAssertEqual(GroupsFeedRules.waiting(["n1"], showing: nil, atTop: false), 0)
    }

    // MARK: The picker

    func testGroupsIsAFeedLikeTheOthersAndUnderMoreUntilStarred() {
        XCTAssertTrue(FeedMenuEntry.menuOrder("").contains(.feed(.groups)))
        XCTAssertFalse(FeedMenuEntry.starred(order: "", hidden: "", starred: nil).contains(.feed(.groups)))
    }

    func testYourFirstGroupStarsItUnlessThePickerIsFull() throws {
        let starred = try XCTUnwrap(FeedMenuEntry.starringGroups(FeedMenuEntry.defaultStarred))
        let saved = FeedMenuOrder.encode(starred.map(\.rawValue))
        XCTAssertEqual(FeedMenuEntry.starred(order: "", hidden: "", starred: saved).map(\.displayName),
                       ["Following", "Discover", "Popular", "Groups", "Media", "diVines", "Live"])
        XCTAssertNil(FeedMenuEntry.starringGroups(starred))
        XCTAssertNil(FeedMenuEntry.starringGroups(Array(FeedMenuEntry.menuOrder("").filter { $0 != .feed(.groups) }.prefix(10))))
    }
}
