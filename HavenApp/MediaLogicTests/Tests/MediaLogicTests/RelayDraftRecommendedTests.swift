import XCTest
@testable import MediaLogic

/// The simple Relays screen's two edits: one switch for My posts and
/// Mentions, and "Use recommended relays".
final class RelayDraftRecommendedTests: XCTestCase {
    private let config = RelayMatrix.Lists(
        read: ["wss://relay.snort.social"], write: ["wss://relay.snort.social"],
        dms: ["wss://inbox.example"], search: ["wss://search.example"], importing: ["wss://import.example"])
    private let published = RelayDraft.Published(
        read: ["wss://nostr.land", "wss://relay.primal.net"], write: ["wss://nostr.land"],
        dms: ["wss://inbox.nostr.wine"], relayListKnown: true, dmListKnown: true)
    private let recommended = ["wss://relay.primal.net", "wss://relay.btcforplebs.com"]

    private func start() -> RelayDraft.State { RelayDraft.start(config, published: published) }
    private func jobs(_ s: RelayDraft.State, _ url: String) -> Set<RelayMatrix.Job> { RelayDraft.jobs(s.draft, RelayMatrix.key(url)) }

    func testSwitchSetsMyPostsAndMentionsTogether() {
        var s = RelayDraft.setJobs(start(), url: "wss://nostr.land", jobs: [.write, .read], on: false)
        XCTAssertTrue(jobs(s, "wss://nostr.land").isDisjoint(with: [.read, .write]))
        XCTAssertTrue(s.yours.contains(RelayMatrix.key("wss://nostr.land")), "row stays in Yours")
        s = RelayDraft.setJobs(s, url: "wss://nostr.land", jobs: [.write, .read], on: true)
        XCTAssertTrue(jobs(s, "wss://nostr.land").isSuperset(of: [.read, .write]))
    }

    func testSwitchingOnADeviceOnlyRelayMakesItYours() {
        // inbox.example is this device's only (not in the published lists).
        XCTAssertFalse(start().yours.contains(RelayMatrix.key("wss://inbox.example")))
        let s = RelayDraft.setJobs(start(), url: "wss://inbox.example", jobs: [.dms], on: true)
        XCTAssertTrue(s.yours.contains(RelayMatrix.key("wss://inbox.example")))
        XCTAssertEqual(RelayDraft.yoursLists(s).dms.map(RelayMatrix.key).sorted(),
                       ["wss://inbox.example", "wss://inbox.nostr.wine"])
    }

    func testUseRecommendedTurnsOthersOffKeepsRowsAndDeviceOnlyJobs() {
        let before = start()
        let s = RelayDraft.useRecommended(before, recommended: recommended)
        for url in recommended {
            XCTAssertEqual(jobs(s, url).intersection([.read, .write, .dms]), [.read, .write, .dms], url)
        }
        // His own relays: off, not deleted.
        XCTAssertTrue(jobs(s, "wss://nostr.land").isDisjoint(with: [.read, .write, .dms]))
        XCTAssertTrue(s.layout.contains { $0.key == RelayMatrix.key("wss://nostr.land") })
        XCTAssertTrue(s.removed.isEmpty)
        // Search and Import stay as they were.
        XCTAssertEqual(s.draft.search, before.draft.search)
        XCTAssertEqual(s.draft.importing, before.draft.importing)
        // Saving publishes exactly the recommended set, unmarked.
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        XCTAssertEqual(plan.relayListTags, recommended.map { ["r", $0] })
        XCTAssertEqual(plan.dmRelays, recommended)
    }
}
