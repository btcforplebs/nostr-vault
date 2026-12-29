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

    /// Hidden bug hunt, pages 10: an hour of half-second ticks at 10 sats a minute. A 1% helper
    /// next to a 99% node got 591.7 sats instead of 6.
    func testAnUnpayableShareIsNeverGivenToTheOthers() {
        let node = L.Recipient(name: "Node", address: "03abcdef", split: 99, type: "node")
        let helper = L.Recipient(name: "Helper", address: "helper@ln.example", split: 1)
        XCTAssertEqual(hour([node, helper])["helper@ln.example"] ?? 0, 6_000, accuracy: 2)
    }

    /// A small share is still paid when everyone can be: each keeps their own remainder.
    func testASmallShareAddsUpOverShortTicks() {
        let artist = L.Recipient(name: "Artist", address: "artist@ln.example", split: 99)
        let helper = L.Recipient(name: "Helper", address: "helper@ln.example", split: 1)
        let owed = hour([artist, helper])
        XCTAssertEqual(owed["helper@ln.example"] ?? 0, 6_000, accuracy: 2)
        XCTAssertEqual(owed["artist@ln.example"] ?? 0, 594_000, accuracy: 2)
    }

    private func hour(_ recipients: [L.Recipient]) -> [String: Double] {
        let uncapped = L.Settings(enabled: true, satsPerMinute: 10, capPerEpisode: 100_000, capPerDay: 100_000)
        var l = L()
        for _ in 0..<7_200 {
            l.accrue(seconds: 0.5, settings: uncapped, recipients: recipients, episode: "e", day: "d", now: 0)
        }
        return l.owed.mapValues { Double($0.msat) }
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

    // Hidden bug hunt, pages 9: a settle with no answer stayed in flight for ever.

    private func sentLedger(quote: String?) -> L {
        var l = L()
        l.accrue(seconds: 6 * 60, settings: on, recipients: [alice], episode: "e", day: "d", now: 0)
        l.markInFlight("alice@ln.example", msat: 60_000, sent: .init(episode: "e", day: "d", account: "acc"))
        if let quote { l.melting("alice@ln.example", mint: "https://mint.example", quote: quote, feeSat: 2) }
        return l
    }

    private func answered(_ l: L, open: Set<String> = [], meltsOpen: Bool = false, state: L.QuoteState?) -> L {
        var l = l
        let sent = l.sent?["alice@ln.example"]
        l.apply(L.answer(for: sent, openQuotes: open, meltsOpen: meltsOpen, state: state), to: "alice@ln.example")
        return l
    }

    func testAnUnansweredSettleClearsOnlyOnADefiniteAnswer() throws {
        // The app stopped mid-payment: what is saved is enough to ask with.
        let saved = try JSONDecoder().decode(L.self, from: JSONEncoder().encode(sentLedger(quote: "q1")))
        XCTAssertEqual(saved.inFlight, ["alice@ln.example"])

        let paid = answered(saved, state: .paid)
        XCTAssertTrue(paid.owed.isEmpty)
        XCTAssertEqual(paid.paidPerEpisode["e"], 62, "counted where it was sent, fee included")

        let unpaid = answered(saved, state: .unpaid)
        XCTAssertEqual(unpaid.due(flush: true, minSat: [:]).map(\.msat), [60_000], "owed again")

        XCTAssertEqual(answered(saved, state: nil), saved, "the mint didn't answer: nothing changes")
        XCTAssertEqual(answered(saved, open: ["q1"], meltsOpen: true, state: .unpaid), saved,
                       "the wallet's own payment is still open: unpaid may change")
        XCTAssertEqual(answered(saved, open: ["q1"], state: .paid).paidPerEpisode["e"], 62)
    }

    func testASettleThatNeverReachedTheWalletIsOwedAgain() {
        let l = sentLedger(quote: nil)
        XCTAssertEqual(answered(l, meltsOpen: true, state: nil), l)
        XCTAssertEqual(answered(l, state: nil).due(flush: true, minSat: [:]).map(\.msat), [60_000])
    }

    /// Stuck by an older version, with no quote kept: over once the wallet has nothing open, and
    /// never paid again, as nobody can say whether it was.
    func testAnOldStuckSettleIsClearedAndNotPaidAgain() throws {
        let old = #"{"owed":{"alice@ln.example":{"msat":0,"since":0,"inFlightMsat":60000}},"paidPerEpisode":{},"paidPerDay":{},"carryMsat":0.5}"#
        let l = try JSONDecoder().decode(L.self, from: Data(old.utf8))
        XCTAssertEqual(answered(l, meltsOpen: true, state: nil), l)
        let cleared = answered(l, state: nil)
        XCTAssertTrue(cleared.owed.isEmpty)
        XCTAssertTrue(cleared.paidPerEpisode.isEmpty)
    }

    /// Tron's review: removing an account deletes its wallet, and its unanswered settle then stayed
    /// in flight for good. The mint alone answers, and "unpaid" is cleared without being owed again.
    func testARemovedAccountsSettleIsAnsweredByTheMintAlone() throws {
        func after(_ l: L, _ state: L.QuoteState?) -> L {
            var l = l
            let sent = l.sent?["alice@ln.example"]
            l.apply(L.answerWithoutWallet(for: sent, state: state), to: "alice@ln.example")
            return l
        }
        XCTAssertEqual(after(sentLedger(quote: nil), nil).due(flush: true, minSat: [:]).map(\.msat), [60_000],
                       "no quote: it never reached the wallet")
        let out = sentLedger(quote: "q1")
        XCTAssertEqual(after(out, .paid).paidPerEpisode["e"], 62)
        let unpaid = after(out, .unpaid)
        XCTAssertTrue(unpaid.owed.isEmpty, "cleared, not owed again")
        XCTAssertTrue(unpaid.paidPerEpisode.isEmpty)
        XCTAssertEqual(after(out, nil), out, "no answer: keeps waiting")

        // Only when the wallet's file is gone; one that won't open keeps waiting.
        let payer = try String(contentsOf: ZapPendingTests.appFile("Services/Audio/ValueStreamPayer.swift"), encoding: .utf8)
        let gone = try XCTUnwrap(payer.range(of: "guard CashuWalletService.exists(accountHex: account) else {\n            return ValueStreamLedger.answerWithoutWallet("))
        let opened = try XCTUnwrap(payer.range(of: "try? CashuWalletService.wallet(accountHex: account)"))
        XCTAssertLessThan(gone.lowerBound, opened.lowerBound)
    }

    func testTheMintsAnswerMustBeAboutThisQuoteAndClear() {
        func state(_ json: String) -> L.QuoteState? { L.quoteState(Data(json.utf8), quote: "q1") }
        XCTAssertEqual(state(#"{"quote":"q1","state":"PAID"}"#), .paid)
        XCTAssertEqual(state(#"{"quote":"q1","state":"UNPAID"}"#), .unpaid)
        XCTAssertNil(state(#"{"quote":"q1","state":"PENDING"}"#))
        XCTAssertNil(state(#"{"quote":"other","state":"UNPAID"}"#))
        XCTAssertNil(state(#"{"detail":"quote not found"}"#))
        XCTAssertNil(state("<html>"))
        XCTAssertEqual(L.quoteURL(mint: "https://mint.example/Bitcoin/", quote: "a/b")?.absoluteString,
                       "https://mint.example/Bitcoin/v1/melt/quote/bolt11/a%2Fb")
    }

    func testTheServiceAsksAboutUnansweredSettles() throws {
        let service = try String(contentsOf: ZapPendingTests.appFile("Services/Audio/ValueStreamService.swift"), encoding: .utf8)
        XCTAssertTrue(service.contains("await ValueStreamPayer.check(ledger.sent?[address]"))
        XCTAssertTrue(service.contains("ledger.apply(answer, to: address)"))
        XCTAssertTrue(service.contains("try await self?.melting(d.address, quote, turn: turn)"))
        let wallet = try String(contentsOf: ZapPendingTests.appFile("Services/Cashu/CashuWalletService.swift"), encoding: .utf8)
        let told = try XCTUnwrap(wallet.range(of: "await willMelt?(quote)"))
        let melt = try XCTUnwrap(wallet.range(of: "try await meltOrPending(quote)"))
        XCTAssertLessThan(told.lowerBound, melt.lowerBound, "the quote is saved before any sats move")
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
