import XCTest
@testable import MediaLogic

/// Boosts (F4 design §4e): the split, zap-or-comment and the comment text.
final class BoostPlanTests: XCTestCase {
    typealias R = ValueStreamLedger.Recipient
    private let key = String(repeating: "b", count: 64)

    func testSplitRoundsDownAndSkipsKeysendAndDust() {
        let alice = R(name: "Alice", address: "alice@ln.example", split: 90)
        let bob = R(name: "Bob", address: "bob@ln.example", split: 10)
        let node = R(name: "Node", address: "03ab", split: 50, type: "node")
        let app = R(name: "App", address: "app@ln.example", split: 5, isFee: true)
        let p = BoostPlan.payments(sats: 1_000, recipients: [alice, bob, node, app])
        XCTAssertEqual(p.map(\.recipient.address), ["alice@ln.example", "bob@ln.example", "app@ln.example"])
        XCTAssertEqual(p.map(\.sats), [570, 63, 50])
        XCTAssertEqual(BoostPlan.total(p), 683)
        XCTAssertEqual(BoostPlan.skipped([alice, bob, node, app], payments: p).map(\.address), ["03ab"])
        let dust = BoostPlan.payments(sats: 5, recipients: [alice, R(address: "tiny@ln.example", split: 1)])
        XCTAssertEqual(dust.map(\.recipient.address), ["alice@ln.example"], "a share under 1 sat isn't sent")
        XCTAssertTrue(BoostPlan.payments(sats: 0, recipients: [alice]).isEmpty)
    }

    func testZapsOnlyWhenTheServiceTakesZapsAndTheKeyIsKnown() {
        let host = R(address: "host@ln.example", split: 1, pubkey: key)
        XCTAssertTrue(BoostPlan.zaps(host, allowsNostr: true))
        XCTAssertFalse(BoostPlan.zaps(host, allowsNostr: nil))
        XCTAssertFalse(BoostPlan.zaps(host, allowsNostr: false))
        XCTAssertFalse(BoostPlan.zaps(R(address: "feed@ln.example", split: 1), allowsNostr: true),
                       "an RSS value recipient has no key to name in p")
    }

    func testCommentCarriesTimeEpisodeAndMessageCutToTheLimit() {
        XCTAssertEqual(BoostPlan.timestamp(754), "12:34")
        XCTAssertEqual(BoostPlan.timestamp(3_723), "1:02:03")
        XCTAssertEqual(BoostPlan.timestamp(.nan), "0:00")
        XCTAssertEqual(BoostPlan.comment(at: 754, episode: "Ep 1", message: "  great show ", allowed: 255),
                       "Boost @12:34 · Ep 1: great show")
        XCTAssertEqual(BoostPlan.comment(at: 754, episode: "Ep 1", message: "", allowed: 255), "Boost @12:34 · Ep 1")
        XCTAssertEqual(BoostPlan.comment(at: 754, episode: "Ep 1", message: "hi", allowed: 12), "Boost @12:34")
        XCTAssertNil(BoostPlan.comment(at: 754, episode: "Ep 1", message: "hi", allowed: 0))
    }

    func testNostrShowAndSongRecipientsCarryTheirKey() {
        let show = String(repeating: "a", count: 64)
        let r = ValueRecipients.forNostrShow(show: show, verifiedHosts: [key], lud16: [key: "host@ln.example"])
        XCTAssertEqual(r.first?.pubkey, key)
        XCTAssertEqual(ValueRecipients.forSong(authorLud16: "me@ln.example", author: key).first?.pubkey, key)
    }

    /// Hidden bug hunt, pages 11: the sheet followed the song playing now, so a boost written over
    /// a song change paid the next song's artist. It is built from the track Boost was tapped on,
    /// and hangs outside `row`, which goes away when the next song has no pill.
    func testTheSheetKeepsTheTrackItWasOpenedOn() throws {
        let text = try String(contentsOf: ZapPendingTests.appFile("Views/Audio/StreamPill.swift"), encoding: .utf8)
        let sheet = try XCTUnwrap(text.range(of: ".sheet(item: $boost)"))
        let row = try XCTUnwrap(text.range(of: "private var row: some View"))
        XCTAssertLessThan(sheet.lowerBound, row.lowerBound)
        XCTAssertTrue(text.contains("BoostTarget(track: track, seconds: MusicPlayerService.shared.elapsed)"))
        XCTAssertTrue(text.contains("recipients(for: boost.track)"))
        XCTAssertTrue(text.contains("BoostSheet(track: boost.track"))
        XCTAssertFalse(text.contains("BoostSheet(track: track"))
    }
}
