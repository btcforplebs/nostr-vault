import XCTest
@testable import MediaLogic

/// Zaps that went through but looked failed (Minibits review, 2026-11-19).
final class ZapPendingTests: XCTestCase {
    let server = "beeb4840aaaa"
    let requestId = "9734aaaa"
    let invoice = "lnbc100u1pzapinvoice"

    private func receipt(bolt11: String? = nil, describedId: String? = nil) -> [[String]] {
        var tags: [[String]] = [["p", "recipient"], ["e", "note"]]
        if let bolt11 { tags.append(["bolt11", bolt11]) }
        if let describedId { tags.append(["description", #"{"kind":9734,"id":"\#(describedId)","tags":[]}"#]) }
        return tags
    }

    // Bug 1: the wait.

    /// Receipt minus request on 2026-11-19: 15, 24, 37 and 96 s; the wallet's 15 s called them all failed.
    func testPaidZapsOf96SecondsAreStillCaught() {
        XCTAssertGreaterThanOrEqual(ZapWait.reply, 37, "most paid zaps get the wallet's answer")
        XCTAssertGreaterThanOrEqual(ZapWait.receipt, 96, "the slowest receipt is still looked for")
        XCTAssertGreaterThan(ZapWait.receipt, ZapWait.reply, "the receipt is still looked for after the wallet's wait ends")
    }

    /// Minibits answers NWC from a push and can take minutes to wake (cashu design §6c): after the
    /// 90 s reply wait, the receipt is still looked for until the pending zap's 10 minutes are up.
    func testReceiptIsLookedForTenMinutes() {
        XCTAssertEqual(ZapWait.receipt, 600, "slow-waking wallets get 10 minutes")
        XCTAssertEqual(ZapWait.receipt, ZapPendingGuard.window, "the pill and the second-zap guard end together")
    }

    func testNoAnswerAfterSendingIsPendingNotFailed() {
        XCTAssertEqual(ZapWaitOutcome.noAnswer(requestSent: true), .pending)
        XCTAssertEqual(ZapWaitOutcome.noAnswer(requestSent: false), .failed, "nothing reached the wallet")
    }

    // Bug 2: which receipt is ours.

    func testReceiptMatchesByInvoiceOrByOurRequest() {
        XCTAssertTrue(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(bolt11: invoice), zapRequestId: requestId,
                                              invoice: invoice, publisher: server))
        XCTAssertTrue(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(bolt11: invoice.uppercased()), zapRequestId: requestId,
                                              invoice: invoice, publisher: server), "bolt11 is case-insensitive")
        XCTAssertTrue(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(describedId: requestId), zapRequestId: requestId,
                                              invoice: invoice, publisher: server))
    }

    func testSomeoneElsesZapToTheSameNoteIsNotOurs() {
        XCTAssertFalse(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(bolt11: "lnbc1other", describedId: "otherreq"),
                                               zapRequestId: requestId, invoice: invoice, publisher: server))
        XCTAssertFalse(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(), zapRequestId: requestId,
                                               invoice: invoice, publisher: server), "no bolt11, no description")
    }

    func testAReceiptFromAnyoneButTheZapServerIsNotTrusted() {
        XCTAssertFalse(ZapReceiptMatch.matches(receiptPubkey: "spoofer", tags: receipt(bolt11: invoice, describedId: requestId),
                                               zapRequestId: requestId, invoice: invoice, publisher: server))
        XCTAssertTrue(ZapReceiptMatch.matches(receiptPubkey: "anyone", tags: receipt(describedId: requestId),
                                              zapRequestId: requestId, invoice: invoice, publisher: nil),
                      "a server that names no publisher: same trust as ZapValidationService")
    }

    func testEmptyIdsNeverMatch() {
        XCTAssertFalse(ZapReceiptMatch.matches(receiptPubkey: server, tags: receipt(bolt11: "", describedId: ""),
                                               zapRequestId: "", invoice: "", publisher: server))
    }

    // Bug 3: ask before zapping the same thing again.

    func testASecondZapToTheSameNoteAsksUntilConfirmedOrTheWindowPasses() {
        var guardrail = ZapPendingGuard()
        let start = Date(timeIntervalSince1970: 1_795_098_000)
        let note = ZapPendingGuard.key(noteId: "ABC", address: nil, pubkey: "pk")
        XCTAssertFalse(guardrail.isPending(note, now: start))
        let first = guardrail.begin(note, now: start)
        XCTAssertTrue(guardrail.isPending(note, now: start.addingTimeInterval(26)), "the 2x 1,000 sats, 26 s apart")
        XCTAssertTrue(guardrail.isPending(ZapPendingGuard.key(noteId: "abc", address: nil, pubkey: "other"), now: start), "same note")
        XCTAssertFalse(guardrail.isPending(ZapPendingGuard.key(noteId: "def", address: nil, pubkey: "pk"), now: start), "another note")
        XCTAssertFalse(guardrail.isPending(note, now: start.addingTimeInterval(ZapPendingGuard.window)))
        guardrail.end(note, first)
        XCTAssertFalse(guardrail.isPending(note, now: start.addingTimeInterval(1)), "receipt seen: no more asking")
    }

    /// Hidden bug hunt, Settings 2: the zap used to count only once its invoice was ready, so a
    /// second tap while the address or signature was on its way paid twice.
    @MainActor
    func testASecondTapWhileTheFirstIsStillPreparingAsks() async throws {
        let pending = try payments()
        var asked = 0
        let first = await pending.claim("e:note") { asked += 1; return false }
        let second = await pending.claim("e:note") { asked += 1; return false }
        XCTAssertNotNil(first, "nothing on its way: no question")
        XCTAssertNil(second, "said no: not zapped again")
        XCTAssertEqual(asked, 1)
    }

    @MainActor
    func testOneThatFailedBeforePayingCanBeTriedAgainWithoutAsking() async throws {
        let pending = try payments()
        let first = await pending.claim("e:note") { XCTFail("asked"); return false }
        pending.end("e:note", try XCTUnwrap(first))
        let retry = await pending.claim("e:note") { XCTFail("asked"); return false }
        XCTAssertNotNil(retry)
    }

    /// "Zap again", and the second fails before paying: the first may still settle.
    @MainActor
    func testAFailedSecondZapDoesNotClearTheFirst() async throws {
        let pending = try payments()
        let firstClaim = await pending.claim("e:note") { false }
        let first = try XCTUnwrap(firstClaim)
        pending.paying("e:note", first)
        let secondClaim = await pending.claim("e:note") { true }
        let second = try XCTUnwrap(secondClaim)
        pending.end("e:note", second)
        XCTAssertTrue(pending.isPending("e:note"))
        pending.end("e:note", first)
        XCTAssertFalse(pending.isPending("e:note"))
    }

    /// The app is closed while the wallet pays: it still asks afterwards. One that never reached
    /// the wallet is forgotten.
    @MainActor
    func testAnUnclearPaymentIsRememberedAfterARestart() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let before = PendingPayments(defaults: defaults)
        let paidClaim = await before.claim("e:paying") { false }
        let paid = try XCTUnwrap(paidClaim)
        before.paying("e:paying", paid)
        _ = await before.claim("e:preparing") { false }
        let after = PendingPayments(defaults: defaults)
        XCTAssertTrue(after.isPending("e:paying"))
        XCTAssertFalse(after.isPending("e:preparing"))
    }

    func testAnUnclearPaymentAsksForADay() {
        var guardrail = ZapPendingGuard()
        let start = Date(timeIntervalSince1970: 1_795_098_000)
        let id = guardrail.begin("e:note", now: start)
        guardrail.paying("e:note", id, now: start)
        XCTAssertTrue(guardrail.isPending("e:note", now: start.addingTimeInterval(3_600)))
        XCTAssertFalse(guardrail.isPending("e:note", now: start.addingTimeInterval(ZapPendingGuard.unclearWindow)))
    }

    /// ZapService claims before its first wait, and gives up the claim on any failure.
    func testZapServiceClaimsBeforeItLooksUpTheAddress() throws {
        let text = try String(contentsOf: Self.appFile("Services/ZapService.swift"), encoding: .utf8)
        let claim = try XCTUnwrap(text.range(of: "pending.claim(pendingKey)"))
        let lookup = try XCTUnwrap(text.range(of: "await Self.freshAddress(passed: lud16"))
        XCTAssertLessThan(claim.lowerBound, lookup.lowerBound)
        XCTAssertNotNil(text.range(of: #"isQuiet != true \{\s*pending\.end\(pendingKey, zapId\)"#, options: .regularExpression))
    }

    /// Tron's review: switching accounts mid-boost paid the rest from the new account.
    func testAPaymentHoldsOnlyForTheAccountThatTapped() {
        XCTAssertTrue(PayingAccount.holds("aa", activeNow: "AA"))
        XCTAssertTrue(PayingAccount.holds("aa", activeNow: "aa", signer: "AA"))
        XCTAssertFalse(PayingAccount.holds("aa", activeNow: "bb"))
        XCTAssertFalse(PayingAccount.holds("aa", activeNow: "aa", signer: "bb"), "signed during a switch and back")
        XCTAssertFalse(PayingAccount.holds("aa", activeNow: "bb", signer: "aa"))
    }

    /// `marks` in this order in the file, each searched for after the one before.
    private func assertOrder(_ path: String, _ marks: [String]) throws {
        let text = try String(contentsOf: Self.appFile(path), encoding: .utf8)
        var from = text.startIndex
        for mark in marks {
            let found = try XCTUnwrap(text.range(of: mark, range: from..<text.endIndex), "\(path): \(mark)")
            from = found.upperBound
        }
    }

    func testTheAccountIsSavedAtTheTapAndCheckedBeforeSigningAndPaying() throws {
        try assertOrder("Services/ZapService.swift",
                        ["let account = account ?? ZapPayer.activeAccountHex()", "await pending.claim(",
                         "try Self.requireActive(account, wallet)\n            guard let signedZapReq", "signEventAsync(",
                         "try Self.requireActive(account, wallet, signer: signedZapReq.pubkey)", "fetchInvoice(",
                         "try Self.requireActive(account, wallet)\n            pending.paying(", "payAndWatch(invoice: invoice, account: account"])
        try assertOrder("Services/Audio/BoostSender.swift",
                        ["out.values.first(where: \\.stopsTheRest)",
                         "if let changed = await whatChanged(context) { return changed }\n            guard let signed", "signEventAsync(",
                         "if let changed = await whatChanged(context, signer: signed.pubkey) { return changed }", "fetchInvoice(",
                         "if let changed = await whatChanged(context) { return changed }", "accountHex: context.account"])
        try assertOrder("Views/Audio/BoostSheet.swift", ["let account = ZapPayer.activeAccountHex()", "account: account, wallet:", "Task {", "BoostSender.send("])
        try assertOrder("Views/Audio/SongSplitZapSheet.swift",
                        ["interactiveDismissDisabled(sending && !finished)", "let account = ZapPayer.activeAccountHex()", "Task {",
                         "account: account, wallet: wallet)", "catch ZapService.ZapError.accountChanged", "return"])
    }

    func testPeopleASongIsSplitBetweenAreNotRepeats() {
        let item = AudioZapItem(target: .track(address: "36787:pk:song"))
        XCTAssertNotEqual(item.pendingItem(paying: "a"), item.pendingItem(paying: "b"))
        XCTAssertEqual(item.pendingItem(paying: "A"), item.pendingItem(paying: "a"))
    }

    /// Hidden bug hunt, pages 12: Cancel closed the sheet while the boost carried on, and opening
    /// it again paid twice. The boost stays pending while it runs, and after an unclear answer.
    @MainActor
    func testABoostIsPendingWhileItRunsAndAfterAnUnclearAnswer() async throws {
        let pending = try payments()
        let paid = await pending.run("boost:song", unclear: { $0 == "unclear" }) { () async -> String in
            XCTAssertTrue(pending.isPending("boost:song"), "sent, not answered: a second boost asks")
            return "paid"
        }
        XCTAssertEqual(paid, "paid")
        XCTAssertFalse(pending.isPending("boost:song"), "a clear answer: no more asking")
        _ = await pending.run("boost:song", unclear: { $0 == "unclear" }) { "unclear" }
        XCTAssertTrue(pending.isPending("boost:song"))
    }

    func testCancelDuringABoostSaysItCantBeCancelledAndSendAsksFirst() throws {
        let text = try String(contentsOf: Self.appFile("Views/Audio/BoostSheet.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("if sending { showsUnderway = true } else { dismiss() }"))
        XCTAssertTrue(text.contains("isPending(pendingKey) { asksAgain = true } else { send() }"))
        XCTAssertTrue(text.contains("PendingPayments.shared.run(pendingKey"))
        XCTAssertFalse(text.contains("sats\") { send() }"), "Send goes through tapSend")
    }

    private let suite = "zap-pending-\(UUID().uuidString)"
    override func tearDown() { UserDefaults().removePersistentDomain(forName: suite) }

    @MainActor
    private func payments() throws -> PendingPayments {
        PendingPayments(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    static func appFile(_ path: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/\(path)")
    }

    func testKeysForStreamsAndPeople() {
        XCTAssertEqual(ZapPendingGuard.key(noteId: "", address: "30311:pk:d", pubkey: "pk"), "a:30311:pk:d")
        XCTAssertEqual(ZapPendingGuard.key(noteId: "", address: nil, pubkey: "PK"), "p:pk")
        XCTAssertNotEqual(ZapPendingGuard.key(noteId: "", address: nil, pubkey: "a"), ZapPendingGuard.key(noteId: "", address: nil, pubkey: "b"))
    }

    // Bug 5: zap lines in relay.log.

    func testZapAndNWCLinesAreKeptInTheRelaysShape() {
        XCTAssertTrue(ZapLogLine.isZapLine("Zap: Starting zap for a@b.c (21 sats)"))
        XCTAssertTrue(ZapLogLine.isZapLine("NWC: Connecting to wss://relay"))
        XCTAssertFalse(ZapLogLine.isZapLine("Feed: loaded"))
        let line = ZapLogLine.line("NWC: two\nlines", level: "warn", at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(line.hasSuffix(" WARN NWC: two lines\n"), line)
        XCTAssertNotNil(line.range(of: #"^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2} "#, options: .regularExpression),
                        "the relay's own time shape, which RelayLogParser strips")
    }
}
