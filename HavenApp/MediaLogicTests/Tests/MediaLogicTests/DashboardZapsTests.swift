import XCTest
@testable import MediaLogic

/// The Dashboard's zaps pill: what counts on each side, and where the bolt sits.
@MainActor
final class DashboardZapsTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private let friend = String(repeating: "f", count: 64)
    private let myService = String(repeating: "c", count: 64)
    private let friendService = String(repeating: "9", count: 64)
    private let impostor = String(repeating: "d", count: 64)
    private let now = 1_800_000_000
    private var since: Int { now - Int(DashboardZaps.window) }

    /// A well-formed invoice for `sats`. It carries no payment hash, so the
    /// invoice itself is the zap's key.
    private func invoice(_ sats: Int) -> String { "lnbc\(sats * 10)n1pvjluez" }

    private func request(from: String, to: String, sats: Int, signed: Bool = true, anon: Bool = false) -> String {
        var tags: [[String]] = [["p", to], ["amount", "\(sats * 1000)"]]
        if anon { tags.append(["anon"]) }
        let obj: [String: Any] = ["kind": 9734, "pubkey": from, "content": "", "tags": tags, "created_at": 1,
                                  "id": "x", "sig": signed ? "good" : "forged"]
        return String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
    }

    private func receipt(_ id: String, to: String, from: String, sats: Int, publisher: String, ago: Int = 60,
                         signed: Bool = true, requestSigned: Bool = true, charged: Int? = nil, anon: Bool = false,
                         named: String? = nil) -> [String: Any] {
        var tags: [[String]] = [["p", to], ["bolt11", invoice(charged ?? sats)],
                                ["description", request(from: from, to: to, sats: sats, signed: requestSigned, anon: anon)]]
        if let named { tags.append(["P", named]) }
        return ["id": id, "kind": 9735, "pubkey": publisher, "created_at": now - ago, "tags": tags,
                "sig": signed ? "good" : "forged"]
    }

    /// Relays that return `events`, answering (EOSE) unless told not to. Signed
    /// means `sig == "good"`. `myService` speaks for me, `friendService` for friend.
    private func checks(_ events: [[String: Any]], answers: Bool = true, serviceAnswers: Bool = true,
                        hasAddress: Bool = true, asked: (([URL]) -> Void)? = nil) -> DashboardZapsCounter.Checks {
        let services = [me: myService, friend: friendService]
        return DashboardZapsCounter.Checks(
            query: { _, relays, onAnswered in
                asked?(relays)
                if answers { onAnswered() }
                return events
            },
            isSigned: { ($0["sig"] as? String) == "good" },
            isSignedRequest: { $0.contains("\"good\"") },
            publisher: { serviceAnswers ? services[$0] : nil },
            hasZapAddress: { _ in hasAddress })
    }

    private let relays = [URL(string: "ws://127.0.0.1:1/inbox")!]

    private func received(_ checks: DashboardZapsCounter.Checks) async -> DashboardZapSide {
        await DashboardZapsCounter.received(me: me, relays: relays, since: since, using: checks)
    }

    // MARK: Fix (a): the inbox

    func testYourVaultsInboxIsAskedFirst() {
        let asked = DashboardZapsCounter.receivedRelays(vault: "ws://127.0.0.1:4869/", readRelays: ["wss://read.test"])
        XCTAssertEqual(asked.map(\.absoluteString),
                       ["ws://127.0.0.1:4869/inbox", "ws://127.0.0.1:4869", "wss://read.test"])
    }

    // MARK: Fix (b): only your own zap service's receipts

    func testAMadeUpReceiptDoesNotRaiseTheNumber() async {
        let side = await received(checks([
            receipt("1", to: me, from: other, sats: 21, publisher: myService),
            receipt("2", to: me, from: other, sats: 1_000_000, publisher: impostor),
        ]))
        XCTAssertEqual(side.sats, 21)
    }

    func testTheRequestInsideMustCheckOut() async {
        let side = await received(checks([
            receipt("1", to: me, from: other, sats: 21, publisher: myService),
            receipt("2", to: me, from: other, sats: 500, publisher: myService, requestSigned: false),
            receipt("3", to: me, from: other, sats: 600, publisher: myService, signed: false),
            // Asked for 700, the invoice charged 1.
            receipt("4", to: me, from: other, sats: 700, publisher: myService, charged: 1),
            // The receipt names a sender who did not sign the request.
            receipt("5", to: me, from: other, sats: 800, publisher: myService, named: friend),
            // Older than 24 hours.
            receipt("6", to: me, from: other, sats: 900, publisher: myService, ago: 25 * 3600),
        ]))
        XCTAssertEqual(side.sats, 21)
    }

    func testOnePaymentPublishedTwiceCountsOnce() async {
        let side = await received(checks([
            receipt("1", to: me, from: other, sats: 21, publisher: myService),
            receipt("2", to: me, from: other, sats: 21, publisher: myService, ago: 30),
        ]))
        XCTAssertEqual(side.sats, 21)
    }

    func testAnAnonymousZapCountsButNamesNobody() async {
        let side = await received(checks([receipt("1", to: me, from: other, sats: 21, publisher: myService, anon: true)]))
        XCTAssertEqual(side.zaps.map(\.person), [nil])
        XCTAssertEqual(side.sats, 21)
    }

    // MARK: Fix (c): couldn't check is not 0

    func testNoRelayAnsweredIsCouldntCheck() async {
        let side = await received(checks([], answers: false))
        XCTAssertEqual(side, .couldntCheck)
        XCTAssertNil(side.sats)
    }

    func testAnEmptyAnswerIsZero() async {
        let side = await received(checks([]))
        XCTAssertEqual(side, .known([]))
        XCTAssertEqual(side.sats, 0)
    }

    func testReceiptsWithNoAnswerFromYourZapServiceAreCouldntCheck() async {
        let events = [receipt("1", to: me, from: other, sats: 21, publisher: myService)]
        let unasked = await received(checks(events, serviceAnswers: false))
        XCTAssertEqual(unasked, .couldntCheck)
        // No lightning address at all: nobody can zap you, so that is a real 0.
        let noAddress = await received(checks(events, serviceAnswers: false, hasAddress: false))
        XCTAssertEqual(noAddress, .known([]))
    }

    // MARK: Sats you zapped

    func testSentReceiptsNeedYourRequestAndThePayeesService() async {
        let events = [
            receipt("1", to: friend, from: me, sats: 100, publisher: friendService, named: me),
            // Published by someone who is not the payee's zap service.
            receipt("2", to: friend, from: me, sats: 200, publisher: impostor, named: me),
            // Somebody else's zap.
            receipt("3", to: friend, from: other, sats: 300, publisher: friendService),
            // Anonymous: a throwaway key, nobody's.
            receipt("4", to: friend, from: me, sats: 400, publisher: friendService, anon: true),
            // A payee whose service can't be asked.
            receipt("5", to: other, from: me, sats: 500, publisher: friendService),
        ]
        let sent = await DashboardZapsCounter.sentReceipts(me: me, relays: relays, since: since, using: checks(events))
        XCTAssertEqual(sent?.map(\.sats), [100])
        XCTAssertEqual(sent?.first?.person, friend)
        let silent = await DashboardZapsCounter.sentReceipts(me: me, relays: relays, since: since,
                                                             using: checks([], answers: false))
        XCTAssertNil(silent)
    }

    private func walletRow(_ sats: Int, from: String, ago: Int = 60, state: WalletTransaction.State = .settled,
                           direction: WalletTransaction.Direction = .outgoing, signed: Bool = true,
                           anon: Bool = false, zap: Bool = true) -> WalletTransaction {
        let detail = zap ? ZapDetail.fromZapRequest(json: request(from: from, to: friend, sats: sats, signed: signed, anon: anon)) : nil
        let at = Date(timeIntervalSince1970: TimeInterval(now - ago))
        return WalletTransaction(id: UUID().uuidString, direction: direction, state: state, amountSats: sats, feeSats: 1,
                                 description: nil, createdAt: at, settledAt: at, invoice: invoice(sats), zap: detail)
    }

    func testOnlyThisAccountsPaidZapsCountFromTheSharedWallet() {
        let rows = [
            walletRow(100, from: me),
            walletRow(200, from: other),                 // another account on this device
            walletRow(300, from: me, anon: true),        // anonymous
            walletRow(400, from: me, zap: false),        // a payment that is not a zap
            walletRow(500, from: me, state: .pending),   // not paid
            walletRow(600, from: me, state: .failed),
            walletRow(700, from: me, direction: .incoming),
            walletRow(800, from: me, signed: false),     // a request anyone could have written
            walletRow(900, from: me, ago: 25 * 3600),
        ]
        let sent = DashboardZaps.sent(wallet: rows, me: me, since: since, isSignedRequest: { $0.contains("\"good\"") })
        XCTAssertEqual(sent.map(\.sats), [100])
    }

    func testOneZapCountsOnceAcrossLogWalletAndReceipts() {
        let key = DashboardZaps.key(invoice: invoice(100))
        let log = [SentZap(at: now - 60, sats: 100, paymentHash: key),
                   SentZap(at: now - 120, sats: 50, paymentHash: DashboardZaps.key(invoice: invoice(50))),
                   SentZap(at: now - 30 * 3600, sats: 999, paymentHash: "old")]
        let wallet = [DashboardZap(key: key, sats: 100, at: now - 58, person: friend)]
        let receipts = [DashboardZap(key: key, sats: 100, at: now - 55, person: friend, postId: "post"),
                        DashboardZap(key: "elsewhere", sats: 7, at: now - 10, person: other)]
        let sent = DashboardZaps.sent(log: log, wallet: wallet, receipts: receipts, since: since)
        XCTAssertEqual(sent.map(\.sats), [7, 100, 50])
        XCTAssertEqual(sent.reduce(0) { $0 + $1.sats }, 157)
        // The log keeps no names: the receipt says who the zap was for.
        XCTAssertEqual(sent[1].person, friend)
        XCTAssertEqual(sent[1].postId, "post")
        XCTAssertNil(sent[2].person)
    }

    /// As on web: the log is a source only when it holds a zap from the last 24 hours.
    func testSatsYouZappedIsCouldntCheckOnlyWhenNothingCouldSay() {
        let recent = [SentZap(at: now - 60, sats: 21, paymentHash: "h")]
        let old = [SentZap(at: now - 30 * 3600, sats: 21, paymentHash: "old")]
        XCTAssertEqual(DashboardZaps.sentSide(log: [], wallet: nil, receipts: nil, since: since), .couldntCheck)
        XCTAssertEqual(DashboardZaps.sentSide(log: old, wallet: nil, receipts: nil, since: since), .couldntCheck)
        XCTAssertEqual(DashboardZaps.sentSide(log: recent, wallet: nil, receipts: nil, since: since).sats, 21)
        XCTAssertEqual(DashboardZaps.sentSide(log: [], wallet: nil, receipts: [], since: since), .known([]))
        XCTAssertEqual(DashboardZaps.sentSide(log: [], wallet: [], receipts: nil, since: since), .known([]))
    }

    // MARK: The bolt

    func testTheBoltSitsWhereTheTwoSidesMeet() {
        let x = { ZapPillMath.boltX(received: $0, sent: $1, left: 0, right: 300) }
        XCTAssertEqual(x(100, 100), 150)
        XCTAssertEqual(x(200, 100), 200)
        // The smaller side never gets thinner than 32 pt.
        XCTAssertEqual(x(48_200, 21), 300 - ZapPillMath.minSide)
        XCTAssertEqual(x(21, 48_200), ZapPillMath.minSide)
        // Only one side: against the far end.
        XCTAssertEqual(x(500, 0), 300 - ZapPillMath.endInset)
        XCTAssertEqual(x(0, 500), ZapPillMath.endInset)
        // Nothing, or a number missing: the middle, never a ratio.
        XCTAssertEqual(x(0, 0), 150)
        XCTAssertEqual(x(nil, 500), 150)
        XCTAssertEqual(x(500, nil), 150)
    }
}
