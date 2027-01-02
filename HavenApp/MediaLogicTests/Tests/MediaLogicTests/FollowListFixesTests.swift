import XCTest
@testable import MediaLogic

/// The three follow list fixes from the 3.5.4 user report (2027-01-02),
/// twins of Android #4557: rows stay put, Vault's own client tag on kind 3,
/// and no second feed reload after a failed follow.
final class FollowListFixesTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)
    private let vault = "Nostr Vault on iOS"
    private var own: [String] { ["client", vault] }

    // MARK: Rows stay put

    func testGroupsFollowTheListWhileItLoadsThenHold() {
        let p = FollowListPlacement()
        XCTAssertEqual(p.groups([], known: false), [])
        XCTAssertEqual(p.groups([a], known: false), [a])
        XCTAssertEqual(p.groups([a, b], known: true), [a, b])
        // A follow, an unfollow, a rollback: the groups don't move.
        XCTAssertEqual(p.groups([a, b, c], known: true), [a, b])
        XCTAssertEqual(p.groups([a], known: true), [a, b])
        XCTAssertEqual(p.groups([a, b], known: true), [a, b])
    }

    func testAnUnfollowedRowStaysOnYourFollowingTab() {
        let p = FollowListPlacement()
        XCTAssertEqual(p.rows([a, b, c], known: true), [a, b, c])
        XCTAssertEqual(p.rows([a, c], known: true), [a, b, c])
        // Followed back: still one row, in its place.
        XCTAssertEqual(p.rows([a, c, b], known: true), [a, b, c])
    }

    func testSomeoneFollowedElsewhereGoesAtTheEnd() {
        let p = FollowListPlacement()
        _ = p.rows([b, c], known: true)
        XCTAssertEqual(p.rows([a, c], known: true), [b, c, a])
    }

    func testRowsFollowTheListUntilItIsKnown() {
        let p = FollowListPlacement()
        XCTAssertEqual(p.rows([a], known: false), [a])
        XCTAssertEqual(p.rows([], known: false), [])
        XCTAssertEqual(p.rows([b], known: true), [b])
        XCTAssertEqual(p.rows([], known: true), [b])
    }

    // MARK: Vault's own client tag

    func testAnotherAppsClientTagBecomesOursInItsPlace() {
        let base = [["client", "Amethyst"], ["t", "nostr"], ["p", a, "wss://x"]]
        let edited = ListMerge.contactEdit(base: base, before: [["p", a]], after: [["p", a], ["p", b]])
        XCTAssertEqual(ListMerge.withClientTag(edited, name: vault), [own, ["t", "nostr"], ["p", a, "wss://x"], ["p", b]])
    }

    func testEveryOldClientTagGoesOnlyOneOfOursStays() {
        let tags = [["t", "a"], ["client", "Amethyst", "31990:x:y"], ["p", a], ["client", vault]]
        XCTAssertEqual(ListMerge.withClientTag(tags, name: vault), [["t", "a"], own, ["p", a]])
        // Already ours: the same list back.
        XCTAssertEqual(ListMerge.withClientTag([["p", a], own], name: vault), [["p", a], own])
    }

    func testNoClientTagGetsOursAtTheEnd() {
        XCTAssertEqual(ListMerge.withClientTag([["p", a], ["p", b]], name: vault), [["p", a], ["p", b], own])
        XCTAssertEqual(ListMerge.withClientTag([], name: vault), [own])
    }

    func testAnUnfollowTakesOnlyTheFollowAndTheOldClientTag() {
        let base = [["p", a], ["client", "Amethyst"], ["p", b, "", "bobby"], ["a", "30000:\(b):x"]]
        let edited = ListMerge.contactEdit(base: base, before: [["p", a], ["p", b]], after: [["p", a]])
        XCTAssertEqual(ListMerge.withClientTag(edited, name: vault), [["p", a], own, ["a", "30000:\(b):x"]])
    }

    func testANuclearCutKeepsEveryOtherTag() {
        guard case .ready(let tags) = NuclearUnfollowPlan.newTags(base: [["t", "nostr"], ["p", a], ["p", b], ["client", "x"]], removing: [b]) else {
            return XCTFail("expected a cut")
        }
        XCTAssertEqual(ListMerge.withClientTag(tags, name: vault), [["t", "nostr"], ["p", a], own])
    }

    // MARK: No second feed reload

    private func entry(_ authors: [String], distant: [String] = []) -> FeedSubscriptionLedger.Entry {
        .init(authors: authors, distant: distant)
    }

    func testAFailedFollowSendsNothing() {
        // Followed {b, c}; the tap on a re-sent with a; the save failed, {b, c} comes back.
        XCTAssertFalse(FollowRollbackResend.needed(desired: [b, c], desiredDistant: [], sent: entry([a, b, c])))
    }

    func testAFailedUnfollowWithNoSendSinceSendsNothing() {
        // The unfollow tap of b sends nothing, so the REQ still holds b.
        XCTAssertFalse(FollowRollbackResend.needed(desired: [b, c], desiredDistant: [], sent: entry([b, c])))
    }

    func testARelayThatReconnectedWithoutTheUnfollowedOneResends() {
        // Unfollowed b; the relay reconnected while the save waited and was sent {c}.
        XCTAssertTrue(FollowRollbackResend.needed(desired: [b, c], desiredDistant: [], sent: entry([c])))
    }

    func testALaterTapsResendWithoutTheUnfollowedOneResends() {
        // Unfollowed b, then followed a, which re-sent {a, c}; both refused, {b, c} comes back.
        XCTAssertTrue(FollowRollbackResend.needed(desired: [b, c], desiredDistant: [], sent: entry([a, c])))
    }

    func testNoLiveRequestSendsOnlyWhenThereIsSomeoneToAskFor() {
        XCTAssertTrue(FollowRollbackResend.needed(desired: [b], desiredDistant: [], sent: nil))
        XCTAssertFalse(FollowRollbackResend.needed(desired: [], desiredDistant: [], sent: nil))
    }

    func testChangedDistantAuthorsResend() {
        XCTAssertTrue(FollowRollbackResend.needed(desired: [b], desiredDistant: [c], sent: entry([a, b], distant: [])))
    }
}
