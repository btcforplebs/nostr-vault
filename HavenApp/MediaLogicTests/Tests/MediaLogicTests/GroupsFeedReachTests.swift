import XCTest
@testable import MediaLogic

/// How far back the Groups feed has read, and when it stops.
final class GroupsFeedReachTests: XCTestCase {
    private let now = 10_000

    private func read(_ reach: inout GroupsFeedReach, newest times: [Int]) {
        reach.beginNewest()
        for at in times { reach.newest(at: at, now: now) }
        reach.endNewest()
    }

    private func read(_ reach: inout GroupsFeedReach, older times: [Int], _ sub: String = "o") {
        reach.beginOlder(sub)
        for at in times { reach.older(at: at, sub: sub) }
        reach.endOlder(sub)
    }

    /// Times are counted whether the event shows or not, so a page of nothing
    /// but group messages is a step back.
    func testAPageWithNothingToShowIsNotTheEnd() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [900, 800])
        read(&reach, older: [700, 600])
        XCTAssertEqual(reach.floor, 600)
        XCTAssertFalse(reach.reachedEnd)
        read(&reach, older: [])
        XCTAssertTrue(reach.reachedEnd)
    }

    func testAnEmptyRelayIsReadAtOnce() {
        var reach = GroupsFeedReach()
        XCTAssertEqual(reach.wholeFrom, .max)
        read(&reach, newest: [])
        XCTAssertTrue(reach.reachedEnd)
    }

    func testARelayThatRepeatsItselfEnds() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [900, 800])
        read(&reach, older: [900, 800])
        XCTAssertTrue(reach.reachedEnd)
        XCTAssertEqual(reach.floor, 800)
    }

    /// Posts read before are kept, but Notes leaves them out until the gap is read.
    func testAGapIsReadBeforeWhatIsUnderItShows() {
        var reach = GroupsFeedReach()
        reach.loaded(newest: 110, oldest: 100)
        XCTAssertEqual(reach.wholeFrom, 100)
        read(&reach, newest: [900, 800])
        XCTAssertEqual(reach.wholeFrom, 800)
        read(&reach, older: [500, 105])
        XCTAssertEqual(reach.wholeFrom, 105)
    }

    func testAPageThatReachesWhatWasHereKeepsIt() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [300, 200])
        read(&reach, older: [])
        read(&reach, newest: [400, 300, 250])
        XCTAssertEqual(reach.floor, 200)
        XCTAssertTrue(reach.reachedEnd)
    }

    /// Posts that came in live before the line dropped don't hide what was missed after.
    func testLivePostsDontHideAGapAfterADrop() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [300, 200])
        reach.newest(at: 350, now: now)
        XCTAssertEqual(reach.floor, 200)
        read(&reach, newest: [900, 800])
        XCTAssertEqual(reach.floor, 800)
        read(&reach, newest: [950, 900])
        XCTAssertEqual(reach.floor, 800)
    }

    func testAPostDatedAheadDoesntCountAsReadUpToThere() {
        var reach = GroupsFeedReach()
        reach.beginNewest()
        reach.newest(at: 99_999, now: 300)
        reach.newest(at: 200, now: 300)
        reach.endNewest()
        read(&reach, newest: [900, 800])
        XCTAssertEqual(reach.floor, 800)
    }

    func testAPageThatWasGivenUpOnDoesntCount() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [900, 800])
        reach.beginOlder("1")
        reach.older(at: 700, sub: "1")
        reach.beginOlder("2")
        reach.older(at: 600, sub: "1")
        reach.endOlder("1")
        XCTAssertEqual(reach.floor, 800)
        XCTAssertFalse(reach.reachedEnd)
    }

    func testAFullListReadsAgainFromWhereItWasCut() {
        var reach = GroupsFeedReach()
        read(&reach, newest: [900, 800])
        read(&reach, older: [])
        reach.dropped(to: 850)
        XCTAssertEqual(reach.floor, 850)
        XCTAssertFalse(reach.reachedEnd)
    }

    func testReadsOnPastEmptyPagesFiveAtMost() {
        XCTAssertTrue(GroupsFeedRules.readsOn(shown: 40, before: 40, media: false, pages: 0))
        XCTAssertFalse(GroupsFeedRules.readsOn(shown: 40, before: 40, media: false, pages: 5))
        XCTAssertFalse(GroupsFeedRules.readsOn(shown: 41, before: 40, media: false, pages: 0))
        XCTAssertTrue(GroupsFeedRules.readsOn(shown: 11, before: 4, media: true, pages: 0))
        XCTAssertFalse(GroupsFeedRules.readsOn(shown: 11, before: nil, media: false, pages: 0))
    }

    func testARelayOfOnlyGroupChatsIsKnownByItsAnswer() {
        // groups.hzrd149.com, 2026-12-29.
        XCTAssertTrue(GroupsFeedRules.keepsOnlyChats(refused: "blocked: invalid query, must have 'h', 'e' or 'a' tag"))
        XCTAssertFalse(GroupsFeedRules.keepsOnlyChats(refused: "restricted: members only"))
        XCTAssertFalse(GroupsFeedRules.keepsOnlyChats(refused: "blocked: too many filters"))
    }
}
