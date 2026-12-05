import XCTest
@testable import MediaLogic

/// Streaming sats (F4 design §4) and who gets paid (Tron M1).
final class ValueStreamTests: XCTestCase {
    typealias L = ValueStreamLedger
    private let on = L.Settings(enabled: true, satsPerMinute: 10, capPerEpisode: 500, capPerDay: 2_000)
    private let alice = L.Recipient(name: "Alice", address: "alice@ln.example", split: 90)
    private let bob = L.Recipient(name: "Bob", address: "bob@ln.example", split: 10)
    private let node = L.Recipient(name: "Node", address: "03abcdef", split: 50, type: "node")
    private let app = L.Recipient(name: "App", address: "app@ln.example", split: 5, isFee: true)

    // MARK: - Clock

    func testMediaClockCountsContentNotWallTime() {
        XCTAssertEqual(L.contentSeconds(from: 10, to: 11, wall: 0.5, rate: 2, playing: true), 1, "2x pays per episode minute")
        XCTAssertEqual(L.contentSeconds(from: 10, to: 300, wall: 0.5, rate: 1, playing: true), 0, "a seek counts nothing")
        XCTAssertEqual(L.contentSeconds(from: 10, to: 11, wall: 1, rate: 1, playing: false), 0, "paused counts nothing")
        XCTAssertEqual(L.contentSeconds(from: 20, to: 10, wall: 1, rate: 1, playing: true), 0, "back counts nothing")
    }

    // MARK: - Splits

    func testFeeOffTheTopThenSplitsAndNodeShareIsDropped() {
        let s = L.shares(100_000, recipients: [alice, bob, app])
        XCTAssertEqual(s["app@ln.example"]!, 5_000, accuracy: 0.01)
        XCTAssertEqual(s["alice@ln.example"]!, 85_500, accuracy: 0.01)
        XCTAssertEqual(s["bob@ln.example"]!, 9_500, accuracy: 0.01)
        let withNode = L.shares(100_000, recipients: [alice, node])
        XCTAssertEqual(withNode.count, 1)
        XCTAssertEqual(withNode["alice@ln.example"]!, 64_285.71, accuracy: 0.1, "node's share isn't given to Alice")
    }

    // MARK: - Accrue, settle, caps

    func testAccruesOnlyWhenOnAndSettlesInBatches() {
        var l = L()
        l.accrue(seconds: 60, settings: L.Settings(), recipients: [alice], episode: "e", day: "d", now: 0)
        XCTAssertTrue(l.owed.isEmpty, "off by default")
        l.accrue(seconds: 4 * 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0)
        XCTAssertEqual(l.owed["alice@ln.example"]?.msat, 40_000)
        XCTAssertTrue(l.due(flush: false, minSat: [:]).isEmpty, "40 sats is under the 50 floor")
        XCTAssertEqual(l.due(flush: true, minSat: [:]).map(\.msat), [40_000], "an episode end pays what's owed")
        XCTAssertTrue(l.due(flush: true, minSat: ["alice@ln.example": 100]).isEmpty, "never under the service minimum")
        l.accrue(seconds: 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0)
        XCTAssertEqual(l.due(flush: false, minSat: [:]).map(\.msat), [50_000])
    }

    func testInFlightIsNotPaidTwiceAndAFailureIsOwedAgain() {
        var l = L()
        l.accrue(seconds: 6 * 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0)
        l.markInFlight("alice@ln.example", msat: 60_000)
        XCTAssertTrue(l.due(flush: true, minSat: [:]).isEmpty, "in flight: never sent again")
        l.failed("alice@ln.example", msat: 60_000)
        XCTAssertEqual(l.due(flush: true, minSat: [:]).map(\.msat), [60_000])
        l.markInFlight("alice@ln.example", msat: 60_000)
        l.settled("alice@ln.example", msat: 60_000, feeSat: 2, episode: "e", day: "d")
        XCTAssertNil(l.owed["alice@ln.example"])
        XCTAssertEqual(l.paidPerEpisode["e"], 62, "fees count toward the caps")
        XCTAssertEqual(l.paidPerDay["d"], 62)
    }

    func testCapsStopStreaming() {
        var l = L()
        l.paidPerEpisode["e"] = 499
        XCTAssertTrue(l.accrue(seconds: 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0))
        XCTAssertFalse(l.accrue(seconds: 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0),
                       "500 per episode reached")
        var day = L()
        day.paidPerDay["d"] = 2_000
        XCTAssertFalse(day.accrue(seconds: 60, settings: on, recipients: [alice], episode: "x", day: "d", now: 0))
        XCTAssertTrue(day.owed.isEmpty)
    }

    func testFeeCheckAndLeftovers() {
        XCTAssertFalse(L.feeTooHigh(amountSat: 100, feeReserveSat: 10))
        XCTAssertTrue(L.feeTooHigh(amountSat: 50, feeReserveSat: 6))
        var l = L()
        l.accrue(seconds: 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 1_000)
        XCTAssertEqual(l.dropOld(now: 1_000 + 29 * 86_400), [])
        XCTAssertEqual(l.dropOld(now: 1_000 + 30 * 86_400), ["alice@ln.example"])
    }

    func testCommentIsCutToWhatTheServiceAllows() {
        XCTAssertNil(L.comment(show: "S", episode: "E", allowed: nil))
        XCTAssertEqual(L.comment(show: "S", episode: "E", allowed: 8), "Stream ·")
        XCTAssertEqual(L.comment(show: "S", episode: "E", allowed: 255), "Stream · S · E · via Nostr Vault")
    }

    // MARK: - Who (Tron M1)

    func testNostrShowPaysVerifiedHostsNeverTheShowKey() {
        let show = String(repeating: "a", count: 64), host = String(repeating: "b", count: 64)
        let unverified = String(repeating: "c", count: 64)
        let r = ValueRecipients.forNostrShow(show: show, verifiedHosts: [show, host],
                                             lud16: [show: "thief@ln.example", host: "host@ln.example",
                                                     unverified: "x@ln.example"])
        XCTAssertEqual(r.map(\.address), ["host@ln.example"])
        XCTAssertTrue(ValueRecipients.forNostrShow(show: show, verifiedHosts: [], lud16: [show: "thief@ln.example"]).isEmpty)
    }

    func testFeedRecipientsAndSkippedLine() {
        let value = [PodcastValueRecipient(name: "Alice", type: "lnaddress", address: "alice@ln.example", split: 50),
                     PodcastValueRecipient(name: "Bob", type: "node", address: "03ab", split: 50)]
        let r = ValueRecipients.forFeed(value)
        XCTAssertEqual(r.filter(\.payable).map(\.address), ["alice@ln.example"])
        XCTAssertEqual(ValueRecipients.skippedLine(r), "1 of 2 recipients can be paid; Bob needs keysend.")
        XCTAssertEqual(ValueRecipients.forSong(authorLud16: "me@ln.example").map(\.address), ["me@ln.example"])
        XCTAssertTrue(ValueRecipients.forSong(authorLud16: nil).isEmpty)
    }

    // MARK: - Invoice check (F4-FIX 2)

    /// A streaming settle checks the service's invoice is for exactly the
    /// batch (ZapInvoiceCheck, as Boost and zaps do) before it melts.
    func testSettleChecksTheInvoiceBeforeItMelts() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/Services/Audio/ValueStreamPayer.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let check = try XCTUnwrap(text.range(of: "ZapInvoiceCheck.problem(invoice: bolt11, amountMsat: Int(msat)) == nil"))
        let melt = try XCTUnwrap(text.range(of: "wallet.payInvoice("))
        XCTAssertLessThan(check.lowerBound, melt.lowerBound, "the check runs before the melt")
    }
}
