import XCTest
@testable import MediaLogic

/// Settings > Relays for an account with no relay list anywhere (Tod
/// 2026-12-16, Logen "fix fully"): user.kindpag.es took ~7.4 s to answer
/// "none", the lookup gave up at 6 s, so the list never settled and every
/// Save kept it on this device. Now Save asks once and publishes on yes; a
/// list found anywhere keeps the old guard.
final class RelayDraftNoListTests: XCTestCase {
    private let added = "wss://nos.lol"

    private func state(known: Bool, noneFound: Bool) -> RelayDraft.State {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let published = RelayDraft.Published(relayListKnown: known, dmListKnown: true, relayListNoneFound: noneFound)
        let s = RelayDraft.start(lists, published: published)
        return RelayDraft.add(s, url: added, jobs: [.read, .write])
    }

    func testNoneFoundOnlyWithNoCopyAnywhere() {
        XCTAssertTrue(RelayDraft.noneFound(found: false, heldSignedAt: nil))
        XCTAssertFalse(RelayDraft.noneFound(found: true, heldSignedAt: nil))
        XCTAssertFalse(RelayDraft.noneFound(found: false, heldSignedAt: 1_700_000_000), "a copy seen this session is a list")
    }

    func testUnsettledNoListIsHeldButConfirmable() {
        let plan = RelayDraft.plan(state(known: false, noneFound: true), ownRelays: [], ownInbox: "")
        XCTAssertNil(plan.relayListTags, "nothing goes out before the confirm")
        XCTAssertTrue(plan.relayListHeld)
        XCTAssertTrue(plan.relayListConfirmable)
        XCTAssertFalse(plan.confirmedNoList)
    }

    func testConfirmedNoListPublishes() throws {
        let plan = RelayDraft.plan(state(known: false, noneFound: true), ownRelays: [], ownInbox: "", confirmedNoList: true)
        let tags = try XCTUnwrap(plan.relayListTags)
        XCTAssertTrue(tags.contains { RelayMatrix.key($0[1]) == RelayMatrix.key(added) }, "\(tags)")
        XCTAssertFalse(plan.relayListHeld)
        XCTAssertTrue(plan.confirmedNoList)
    }

    func testFoundButUnsettledListKeepsTheGuard() {
        let s = state(known: false, noneFound: false)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertTrue(plan.relayListHeld)
        XCTAssertFalse(plan.relayListConfirmable, "a list exists somewhere: no confirm offered")
        let forced = RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true)
        XCTAssertNil(forced.relayListTags, "confirming can't publish over a found list")
        XCTAssertTrue(forced.relayListHeld)
        XCTAssertFalse(forced.confirmedNoList)
    }

    func testSettledNoneNeedsNoConfirm() {
        let plan = RelayDraft.plan(state(known: true, noneFound: true), ownRelays: [], ownInbox: "")
        XCTAssertNotNil(plan.relayListTags)
        XCTAssertFalse(plan.relayListConfirmable)
    }

    func testSetupNeverConfirms() {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let published = RelayDraft.Published(relayListNoneFound: true, hasAccount: false)
        let s = RelayDraft.add(RelayDraft.start(lists, published: published), url: added, jobs: [.read, .write])
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true)
        XCTAssertNil(plan.relayListTags, "setup publishes on Continue")
        XCTAssertFalse(plan.relayListConfirmable)
    }

    func testSaveRecheckAfterConfirm() {
        let s = state(known: false, noneFound: true)
        let confirmed = RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true)
        let stillNone = RelayDraft.Published(dmListKnown: true, relayListNoneFound: true)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: stillNone, plan: confirmed).relayList, .ok)
        let foundMeanwhile = RelayDraft.Published(read: ["wss://relay.damus.io"], dmListKnown: true, relayListNoneFound: false)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: foundMeanwhile, plan: confirmed).relayList, .unknown,
                       "a list turned up meanwhile: refuse")
        let settledFound = RelayDraft.Published(read: ["wss://relay.damus.io"], relayListKnown: true, dmListKnown: true)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: settledFound, plan: confirmed).relayList, .changed)
    }

    func testOwnListLookupsAskPrimalButOnlyIndexersSettle() {
        XCTAssertTrue(RelayIndexers.ownListLookups.contains("wss://relay.primal.net"))
        XCTAssertFalse(RelayDraft.settlingIndexers.contains("wss://relay.primal.net"))
        XCTAssertGreaterThanOrEqual(RelayIndexers.ownListTimeout, 8, "user.kindpag.es needs ~7.4 s to say none")
        XCTAssertTrue(RelayDraft.settled(found: false, answeredBy: Set(RelayIndexers.all)))
    }

    func testConfirmWordsMatchTheSpec() {
        XCTAssertEqual(RelaysPageLogic.Words.noListConfirm, "No relay list found anywhere. Publish this one?")
    }
}
