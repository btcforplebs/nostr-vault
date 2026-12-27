import XCTest
@testable import MediaLogic

/// When a DM read may move its relay's mark (#1744).
final class DMReadProgressTests: XCTestCase {
    private var progress = DMReadProgress()

    override func setUp() {
        progress = DMReadProgress()
        progress.begin(read(.nip04, ["in", "out"]))
    }

    private func read(_ kind: DMRelayMark.Kind, _ subIds: Set<String>, relay: String = "wss://one") -> DMReadProgress.Read {
        .init(account: "a", relay: relay, kind: kind, startedAt: 9, previous: 4, subIds: subIds)
    }

    func testDoneOnceWhenEveryREQIsAnswered() {
        XCTAssertTrue(progress.answered(subId: "in").isEmpty)
        XCTAssertTrue(progress.answered(subId: "in").isEmpty)
        XCTAssertTrue(progress.answered(subId: "an earlier read's").isEmpty)
        XCTAssertEqual(progress.answered(subId: "out").map(\.startedAt), [9])
        XCTAssertTrue(progress.answered(subId: "out").isEmpty)
    }

    /// Held in the background, no answer from the signer, no key.
    func testAMessageStillWaitingKeepsTheReadOpen() {
        progress.queued("m")
        progress.arrived("m", subId: "in")
        XCTAssertTrue(progress.answered(subId: "in").isEmpty)
        XCTAssertTrue(progress.answered(subId: "out").isEmpty)
        XCTAssertEqual(progress.opened(["m"]).count, 1)
    }

    /// The same message from two relays holds both reads.
    func testAMessageAlreadyWaitingHoldsTheNextReadToo() {
        progress.queued("m")
        progress.arrived("m", subId: "in")
        progress.begin(read(.nip04, ["two"], relay: "wss://two"))
        progress.arrived("m", subId: "two")
        XCTAssertTrue(progress.answered(subId: "two").isEmpty)
        XCTAssertEqual(progress.opened(["m"]).map(\.relay), ["wss://two"])
    }

    func testAMessageOpenedBeforeItsArrivalIsCountedHoldsNothing() {
        progress.queued("m")
        XCTAssertTrue(progress.opened(["m"]).isEmpty)
        progress.arrived("m", subId: "in")
        _ = progress.answered(subId: "in")
        XCTAssertEqual(progress.answered(subId: "out").count, 1)
    }

    /// It waits for the inbox's Retry, so no later read waits for it.
    func testARefusedMessageHoldsNoRead() {
        progress.queued("m")
        progress.arrived("m", subId: "in")
        XCTAssertTrue(progress.signerRefused("m").isEmpty)
        progress.queued("m")
        progress.arrived("m", subId: "in")
        _ = progress.answered(subId: "in")
        XCTAssertEqual(progress.answered(subId: "out").count, 1)
    }

    /// A full page isn't the whole relay: the read ends with its last page.
    func testOlderPagesKeepTheReadOpen() {
        progress.continues("in", with: "in2")
        _ = progress.answered(subId: "in")
        XCTAssertTrue(progress.answered(subId: "out").isEmpty)
        progress.queued("m")
        progress.arrived("m", subId: "in2")
        progress.continues("in2", with: "in3")
        XCTAssertTrue(progress.answered(subId: "in2").isEmpty)
        XCTAssertTrue(progress.answered(subId: "in3").isEmpty)
        XCTAssertEqual(progress.opened(["m"]).map(\.startedAt), [9])
    }

    func testClosedForASignInAfterEOSEUndoesTheRead() {
        _ = progress.answered(subId: "in")
        let done = progress.answered(subId: "out")
        XCTAssertTrue(progress.isStillDone(done[0]))
        XCTAssertEqual(progress.closedForAuth(subId: "in")?.previous, 4)
        XCTAssertNil(progress.closedForAuth(subId: "out"))
        XCTAssertFalse(progress.isStillDone(done[0]))
        // Signed in: the same REQs are sent again.
        XCTAssertTrue(progress.answered(subId: "in").isEmpty)
        XCTAssertEqual(progress.answered(subId: "out").count, 1)
    }

    func testClosedForASignInBeforeEOSEHasNothingToUndo() {
        XCTAssertNil(progress.closedForAuth(subId: "in"))
        XCTAssertNil(progress.closedForAuth(subId: "unknown"))
    }

    func testANewReadReplacesTheRelaysLastOfItsKind() {
        progress.begin(read(.wraps, ["w"]))
        progress.begin(read(.nip04, ["in2"], relay: "wss://ONE/"))
        _ = progress.answered(subId: "in")
        XCTAssertTrue(progress.answered(subId: "out").isEmpty)
        XCTAssertEqual(progress.answered(subId: "w").map(\.kind), [.wraps])
        XCTAssertEqual(progress.answered(subId: "in2").count, 1)
    }

    /// The app closes while a remote signer is still opening them: the relay
    /// must be asked again, so it isn't done with its last page.
    func testTheSentCopyCatchUpWaitsForItsMessagesToo() {
        progress.begin(read(.sentCopies, ["bf"]))
        for m in ["opened", "refused"] {
            progress.queued(m)
            progress.arrived(m, subId: "bf")
        }
        XCTAssertTrue(progress.answered(subId: "bf").isEmpty)
        XCTAssertTrue(progress.opened(["opened"]).isEmpty)
        XCTAssertEqual(progress.signerRefused("refused").map(\.kind), [.sentCopies])
        XCTAssertEqual(progress.closedForAuth(subId: "bf")?.kind, .sentCopies)
    }
}
