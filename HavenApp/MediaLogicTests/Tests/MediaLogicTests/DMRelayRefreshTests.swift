import XCTest
@testable import MediaLogic

/// Issue 4529: messages kept going to a contact's old message relays. The
/// rules are in PLANS/NV_DM_RELAY_REFRESH_2026_12_31.md, the same everywhere.
final class DMRelayRefreshTests: XCTestCase {
    private let old = ["wss://old-one.example.com", "wss://old-two.example.com"]
    private let new = ["wss://new-one.example.com", "wss://new-two.example.com", "wss://new-three.example.com"]

    // MARK: Rule 1

    func testASavedListIsLookedUpOnceItsCheckIsADayOldOrMissing() {
        let now: TimeInterval = 1_800_000_000
        XCTAssertTrue(DMRelayRefresh.needsLookup(checkedAt: nil, now: now), "an old saved file has no check date")
        XCTAssertFalse(DMRelayRefresh.needsLookup(checkedAt: now - 23 * 3600, now: now))
        XCTAssertTrue(DMRelayRefresh.needsLookup(checkedAt: now - 24 * 3600, now: now))
        XCTAssertTrue(DMRelayRefresh.needsLookup(checkedAt: now + 60, now: now), "a check dated ahead is not trusted")
        XCTAssertEqual(DMRelayRefresh.wait, 3)
    }

    // MARK: Rule 4

    func testTheNewestSignedListWinsAndAnOlderCopyNeverReplacesIt() {
        XCTAssertTrue(DMRelayRefresh.adopts(date: 200, relays: new, heldDate: 100, held: old))
        XCTAssertFalse(DMRelayRefresh.adopts(date: 100, relays: old, heldDate: 200, held: new), "an index relay's old copy")
        XCTAssertFalse(DMRelayRefresh.adopts(date: 200, relays: new, heldDate: 200, held: new))
        XCTAssertTrue(DMRelayRefresh.adopts(date: 200, relays: new, heldDate: 200, held: old), "the list file fell behind its date")
    }

    // MARK: Rule 5

    func testASavedListWithoutADateGivesWayAndItsRelaysAreKeptForTheSecondRound() {
        XCTAssertTrue(DMRelayRefresh.adopts(date: 1, relays: new, heldDate: nil, held: old))
        let stamp = DMRelayRefresh.stamp(nil, filing: 200, relays: new, over: old)
        XCTAssertEqual(stamp, DMRelayListStamp(listDate: 200, checkedAt: nil, before: old))
        XCTAssertEqual(DMRelayRefresh.untried(list: new, before: stamp.before ?? [], tried: new), old)
        // A later, newer list is two moves on: the undated relays are let go.
        XCTAssertNil(DMRelayRefresh.stamp(stamp, filing: 300, relays: ["wss://c.example.com"], over: new).before)
        // The same list seen again keeps them.
        XCTAssertEqual(DMRelayRefresh.stamp(stamp, filing: 200, relays: new, over: new).before, old)
    }

    // MARK: Rule 6

    func testOnlyAnAnsweredLookupRenewsTheCheckAndFilingAListDoesNot() {
        XCTAssertFalse(DMRelayRefresh.renewsCheck(found: false, answered: 0), "offline is not a check")
        XCTAssertTrue(DMRelayRefresh.renewsCheck(found: false, answered: 1))
        XCTAssertTrue(DMRelayRefresh.renewsCheck(found: true, answered: 0))
        let stamp = DMRelayRefresh.stamp(DMRelayListStamp(listDate: 100, checkedAt: 5, before: nil), filing: 200, relays: new, over: old)
        XCTAssertEqual(stamp.checkedAt, 5)
    }

    func testOldAndPartSavedStampsStillLoad() throws {
        let loaded = try JSONDecoder().decode([String: DMRelayListStamp].self,
                                              from: Data(#"{"a":{},"b":{"listDate":7},"c":{"checkedAt":9.5,"before":["wss://x.example"]}}"#.utf8))
        XCTAssertEqual(loaded["a"], DMRelayListStamp())
        XCTAssertEqual(loaded["b"]?.listDate, 7)
        XCTAssertEqual(loaded["c"]?.before, ["wss://x.example"])
        let repo = try AppSource.read("Services/ProfileRepository.swift")
        XCTAssertTrue(repo.contains(#"appendingPathComponent("dm_relay_lists.json")"#), "the list file keeps its name")
        XCTAssertTrue(repo.contains("decode([String: [String]].self, from: data) else { return [:] }\n        return loaded\n    }\n\n    /// Empty when the file is missing"),
                      "and its old shape: pubkey to relays")
    }

    // MARK: Rule 2

    func testTheSecondRoundGoesOnlyToRelaysNotTriedYet() {
        XCTAssertEqual(DMRelayRefresh.untried(list: new, before: [], tried: old), new)
        XCTAssertEqual(DMRelayRefresh.untried(list: new, before: [], tried: ["wss://NEW-one.example.com/", "wss://new-two.example.com"]),
                       ["wss://new-three.example.com"])
        XCTAssertEqual(DMRelayRefresh.untried(list: old, before: [], tried: old), [], "the same list again: nothing new to try")
        // The cap of 3 is per round: a long list's later relays get their turn.
        let five = (1...5).map { "wss://r\($0).example.com" }
        XCTAssertEqual(DMRelayRefresh.untried(list: five, before: [], tried: Array(five.prefix(3))), Array(five.suffix(2)))
        // Their relays only, as in the first round.
        XCTAssertEqual(DMRelayRefresh.untried(list: ["wss://node.fips", "ws://192.168.1.5", "ws://127.0.0.1:7777"], before: [], tried: []), [])
        XCTAssertEqual(DMSendRelays.theirs(new + old + ["wss://x.example"], besides: []).count, DMSendRelays.max)
    }

    func testASecondRoundCountsEveryRelayInItsNotDeliveredLine() {
        var d = DMDelivery(relayCount: 2, earlier: 3)
        XCTAssertNil(d.record(accepted: false))
        XCTAssertEqual(d.record(accepted: false), .failed("Not delivered: none of their 5 relays took it."))
        var took = DMDelivery(relayCount: 1, earlier: 2)
        XCTAssertEqual(took.record(accepted: true), .delivered)
        XCTAssertEqual(DMDelivery.deadline, 40, "15 s, the 6 s lookup, 15 s more, and a little room")
        XCTAssertEqual(DMRelayRefresh.retryWait, 6)
    }

    /// One extra round per send, never a loop; the deadline ends it too; and
    /// the second round sends the wrap it was handed, signing nothing.
    func testOneSecondRoundAndNoLoop() throws {
        let status = try AppSource.read("Services/DM/DMService+SendStatus.swift")
        let decided = try AppSource.part(of: "Services/DM/DMService+SendStatus.swift", from: "private func decided(", to: "\n    }\n")
        XCTAssertTrue(decided.contains("guard case .failed = outcome, pending.round == 1 else { return settle(messageId, outcome) }"))
        XCTAssertTrue(decided.contains("pending.round = 2"))
        XCTAssertTrue(decided.contains("DMRelayListDates.shared.untriedRelays(for: recipient, tried: tried)"))
        XCTAssertTrue(decided.contains("self.send(messageId, to: more, round: 2, publish: now.publish)"))
        XCTAssertFalse(decided.contains("sign"), "nothing is signed or wrapped again")
        XCTAssertTrue(status.contains("outcome = pending.tally.expire() ?? pending.lookingUp\n            pending.round = 2"))
        let room = try AppSource.part(of: "Services/DM/DMService+RoomSecondRound.swift", from: "private func roomDecided(", to: "\n    }\n")
        XCTAssertTrue(room.contains("guard case .failed(let missed, _) = outcome, pending.round == 1 else { return settleRoom(messageId, outcome) }"))
        XCTAssertFalse(room.contains("sign"))
    }

    // MARK: Rules 1 and 3 in the send path

    func testEverySendAndTryAgainChecksTheListsAgeFirst() throws {
        let lookup = try AppSource.part(of: "Services/DM/DMService+Publishing.swift", from: "func fetchRecipientDMRelays(", to: "// The engine's directory")
        let refresh = try XCTUnwrap(lookup.range(of: "if !refreshed { await DMRelayListDates.shared.refreshStale([pubkey]) }"))
        let known = try XCTUnwrap(lookup.range(of: "if !known.isEmpty { return known }"))
        XCTAssertLessThan(refresh.lowerBound, known.lowerBound, "the saved list is no longer returned before its age is checked")
        // Try again sends afresh through the same lookup: it keeps no relays of its own.
        let sending = try AppSource.read("Services/DM/DMService+Sending.swift")
        XCTAssertEqual(sending.components(separatedBy: "self.fetchRecipientDMRelays(recipientHexPubkey)").count - 1, 2)
        XCTAssertTrue(sending.contains("try await self?.sendNIP17DM(content: content, to: recipientHexPubkey, rumorKind: rumorKind,"))
        let room = try AppSource.read("Services/DM/DMService+RoomSending.swift")
        XCTAssertTrue(room.contains("await DMRelayListDates.shared.refreshStale(recipients)"))
    }

    func testAnUndatedOrOlderCopyCannotReplaceASavedDatedList() throws {
        let fill = try AppSource.read("Services/RelayLoading/EngineRelayListsFill.swift")
        XCTAssertTrue(fill.contains("if dmRelayListCreatedAt[pk] == nil, DMRelayListDates.shared.listDate(pk) == nil, let dm = l.dm,"))
        let processing = try AppSource.read("Services/Nostr/NostrService+MessageProcessing.swift")
        XCTAssertTrue(processing.contains("let held = self.dmRelayListCreatedAt[pubkey] ?? DMRelayListDates.shared.listDate(pubkey)"))
        XCTAssertTrue(RelayDraft.keepsDMList(signed: true, createdAt: 200, than: 100))
        XCTAssertFalse(RelayDraft.keepsDMList(signed: true, createdAt: 100, than: 200))
        // The lookup is the socket one, past the engine's 24-hour store.
        let lookups = try AppSource.part(of: "Services/Nostr/NostrService+Lookups.swift", from: "func lookupDMRelayList(", to: "\n    }\n")
        XCTAssertTrue(lookups.contains("lookupNewestReplaceable(kind: 10050, for: pubkey,"))
        XCTAssertFalse(lookups.contains("EngineLoads"))
    }

    // MARK: Rule 7

    func testAGroupsSecondRoundIsOnlyForThoseItMissed() {
        var first = DMRoomDelivery(relayCounts: [("alice", 1), ("bob", 2), ("carol", 1)])
        XCTAssertNil(first.record("alice", accepted: true))
        XCTAssertNil(first.record("bob", accepted: false))
        XCTAssertNil(first.record("bob", accepted: false))
        XCTAssertEqual(first.record("carol", accepted: false),
                       .failed(missed: ["bob", "carol"], why: "Not delivered: none of their 2 relays took it."))
        XCTAssertNil(first.reason(for: "alice"))
        let earlier = ["bob": (relays: 2, why: first.reason(for: "bob")!), "carol": (relays: 1, why: first.reason(for: "carol")!)]

        // Bob moved: a new relay takes it. Carol has no relay left: still missed, for her first reason.
        var second = DMRoomDelivery(relayCounts: [("bob", 1), ("carol", 0)], earlier: earlier)
        XCTAssertNil(second.record("alice", accepted: true), "alice is not in the second round at all")
        XCTAssertEqual(second.record("bob", accepted: true),
                       .failed(missed: ["carol"], why: "Not delivered: none of their 1 relay took it."))

        // Both found a new relay and both took it: delivered to everyone.
        var both = DMRoomDelivery(relayCounts: [("bob", 1), ("carol", 1)], earlier: earlier)
        XCTAssertNil(both.record("bob", accepted: true))
        XCTAssertEqual(both.record("carol", accepted: true), .delivered)

        // The new relays refuse too: every relay tried is counted.
        var none = DMRoomDelivery(relayCounts: [("bob", 1), ("carol", 1)], earlier: earlier)
        XCTAssertNil(none.record("bob", accepted: false))
        XCTAssertEqual(none.record("carol", accepted: false),
                       .failed(missed: ["bob", "carol"], why: "Not delivered: none of their 3 relays took it."))
    }
}
