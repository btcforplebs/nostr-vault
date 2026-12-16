import XCTest
@testable import MediaLogic

/// Settings › Relays round 2 (Logen 98fe1822, via Tod 2026-12-16): a list
/// found on any relay is known, the DM inbox (10050) gets the none-found
/// confirm too, and the empty list's Fix leads to that confirm.
final class RelayDraftFoundAnywhereTests: XCTestCase {
    private let damus = "wss://relay.damus.io"
    private let nos = "wss://nos.lol"

    // MARK: - 1. Found anywhere = known

    func testCopyFromAnyRelayIsKnown() {
        XCTAssertTrue(RelayDraft.known(foundAt: 1_800_000_000, heldSignedAt: nil, answeredBy: [damus]),
                      "found on one ordinary relay, both indexers silent")
        XCTAssertTrue(RelayDraft.known(foundAt: 1_800_000_000, heldSignedAt: nil, answeredBy: []))
        XCTAssertTrue(RelayDraft.known(foundAt: 1_800_000_000, heldSignedAt: 1_800_000_000, answeredBy: []))
    }

    func testOlderCopyThanTheOneHeldIsNotKnown() {
        XCTAssertFalse(RelayDraft.known(foundAt: 1_700_000_000, heldSignedAt: 1_800_000_000, answeredBy: [damus]),
                       "newest created_at wins: re-signing the older copy would bring it back")
    }

    func testNothingFoundNeedsBothIndexers() {
        XCTAssertFalse(RelayDraft.known(foundAt: nil, heldSignedAt: nil, answeredBy: [damus, "wss://purplepag.es"]))
        XCTAssertTrue(RelayDraft.known(foundAt: nil, heldSignedAt: nil, answeredBy: Set(RelayIndexers.all)))
        XCTAssertFalse(RelayDraft.known(foundAt: nil, heldSignedAt: nil, answeredBy: []), "offline: never known")
    }

    func testFoundListPublishesWithoutAConfirm() throws {
        let known = RelayDraft.known(foundAt: 1_800_000_000, heldSignedAt: nil, answeredBy: [damus])
        let published = RelayDraft.Published(read: [damus], write: [damus], relayListKnown: known, dmListKnown: true)
        let lists = RelayMatrix.Lists(read: [damus], write: [damus], dms: [], search: [], importing: [])
        let s = RelayDraft.add(RelayDraft.start(lists, published: published), url: nos, jobs: [.read, .write])
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertNotNil(plan.relayListTags)
        XCTAssertFalse(plan.relayListHeld)
        XCTAssertFalse(plan.asksNoList)
    }

    func testLookupEndsSoonAfterAFind() {
        XCTAssertLessThan(RelayIndexers.ownListFoundGrace, 3)
        XCTAssertGreaterThan(RelayIndexers.ownListFoundGrace, 0)
    }

    // MARK: - 2. The DM inbox list

    private func dmState(known: Bool, noneFound: Bool) -> RelayDraft.State {
        let lists = RelayMatrix.Lists(read: [damus], write: [damus], dms: [], search: [], importing: [])
        let published = RelayDraft.Published(read: [damus], write: [damus], relayListKnown: true, dmListKnown: known,
                                             dmListNoneFound: noneFound)
        return RelayDraft.add(RelayDraft.start(lists, published: published), url: nos, jobs: [.dms])
    }

    func testNoDMListAnywhereIsHeldButConfirmable() {
        let plan = RelayDraft.plan(dmState(known: false, noneFound: true), ownRelays: [], ownInbox: "")
        XCTAssertNil(plan.dmRelays, "nothing goes out before the confirm")
        XCTAssertTrue(plan.dmListHeld)
        XCTAssertTrue(plan.dmListConfirmable)
        XCTAssertTrue(plan.asksNoList)
        XCTAssertFalse(plan.heldForGood)
        XCTAssertEqual(RelaysPageLogic.Words.noListAsk(plan), "No DM inbox list found anywhere. Publish this one?")
    }

    func testConfirmedNoDMListPublishes() throws {
        let plan = RelayDraft.plan(dmState(known: false, noneFound: true), ownRelays: [], ownInbox: "", confirmedNoList: true)
        let dms = try XCTUnwrap(plan.dmRelays)
        XCTAssertTrue(dms.contains { RelayMatrix.key($0) == RelayMatrix.key(nos) }, "\(dms)")
        XCTAssertTrue(plan.confirmedNoDMList)
        XCTAssertFalse(plan.confirmedNoList, "the relay list was known: nothing to confirm there")
    }

    func testUnansweredDMListIsHeldForGood() {
        let s = dmState(known: false, noneFound: false)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertTrue(plan.dmListHeld)
        XCTAssertFalse(plan.dmListConfirmable)
        XCTAssertTrue(plan.heldForGood)
        XCTAssertNil(RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true).dmRelays,
                     "confirming can't publish over a list nobody was asked about")
    }

    func testDMSaveRecheckAfterConfirm() {
        let s = dmState(known: false, noneFound: true)
        let confirmed = RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true)
        let stillNone = RelayDraft.Published(relayListKnown: true, dmListNoneFound: true)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: stillNone, plan: confirmed).dmInbox, .ok)
        let silent = RelayDraft.Published(relayListKnown: true)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: silent, plan: confirmed).dmInbox, .unknown)
        let foundMeanwhile = RelayDraft.Published(dms: [damus], relayListKnown: true, dmListKnown: true)
        XCTAssertEqual(RelaysPageLogic.checks(opened: s.published, fresh: foundMeanwhile, plan: confirmed).dmInbox, .changed)
    }

    func testBothListsFoundNowhereAskOnce() {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let published = RelayDraft.Published(relayListNoneFound: true, dmListNoneFound: true)
        let s = RelayDraft.add(RelayDraft.start(lists, published: published), url: nos, jobs: [.read, .write, .dms])
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertEqual(RelaysPageLogic.Words.noListAsk(plan), "No relay list or DM inbox list found anywhere. Publish them?")
        let confirmed = RelayDraft.plan(s, ownRelays: [], ownInbox: "", confirmedNoList: true)
        XCTAssertNotNil(confirmed.relayListTags)
        XCTAssertNotNil(confirmed.dmRelays)
    }

    // MARK: - 3. The empty list's Fix

    private func emptyAccount() -> RelayDraft.State {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let published = RelayDraft.Published(dmListKnown: true, relayListNoneFound: true)
        return RelayDraft.start(lists, published: published)
    }

    func testListFoundNowhereShowsItsFix() {
        let line = RelaysPageLogic.health(online: true, published: emptyAccount().published, ownRelay: "", ownInboxes: [damus], reach: [])
        XCTAssertEqual(line.kind, .noPosts)
        XCTAssertEqual(line.fix, .posts)
        let silent = RelayDraft.Published(dmListKnown: true)
        XCTAssertEqual(RelaysPageLogic.health(online: true, published: silent, ownRelay: "", ownInboxes: [damus], reach: []).kind,
                       .unchecked, "nobody answered: still unchecked")
    }

    func testFixOnAListFoundNowhereLeadsToTheConfirm() {
        let next = RelaysPageLogic.addRecommended(emptyAccount(), fix: .posts).state
        let plan = RelayDraft.plan(next, ownRelays: [], ownInbox: "")
        XCTAssertNil(RelaysPageLogic.fixProblem(next, plan: plan, ownRelay: "", ownInboxes: []), "no 'couldn't be checked' refusal")
        let ask = RelaysPageLogic.Words.noListAsk(plan)
        XCTAssertEqual(ask, RelaysPageLogic.Words.noListConfirm)
        XCTAssertTrue(RelaysPageLogic.fixConfirmBody(fix: .posts, others: 0, noList: ask).hasPrefix(RelaysPageLogic.Words.noListConfirm))
        XCTAssertNotNil(RelayDraft.plan(next, ownRelays: [], ownInbox: "", confirmedNoList: true).relayListTags,
                        "Add and publish sends it")
    }

    func testFixOnAnUnansweredListStillRefuses() {
        let lists = RelayMatrix.Lists(read: [], write: [], dms: [], search: [], importing: [])
        let s = RelayDraft.start(lists, published: RelayDraft.Published(dmListKnown: true))
        let next = RelaysPageLogic.addRecommended(s, fix: .posts).state
        let plan = RelayDraft.plan(next, ownRelays: [], ownInbox: "")
        XCTAssertEqual(RelaysPageLogic.fixProblem(next, plan: plan, ownRelay: "", ownInboxes: []), RelaysPageLogic.Health.unchecked)
    }
}
