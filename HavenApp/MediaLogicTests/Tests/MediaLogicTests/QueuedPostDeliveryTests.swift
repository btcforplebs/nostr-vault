import XCTest
@testable import MediaLogic

/// A waiting post that was discarded isn't sent, unless it had already gone out.
@MainActor
final class QueuedPostDeliveryTests: XCTestCase {
    private var waiting = true
    private var sent: [String] = []

    override func setUp() async throws { waiting = true; sent = [] }

    private func run(sign: @escaping () -> String? = { "event" }, right: Bool = true, taken: Bool = true) async -> QueuedPostDelivery.Outcome {
        await QueuedPostDelivery.run(isWaiting: { self.waiting }, sign: { sign() }, isRightAccount: { _ in right },
                                     send: { self.sent.append($0); return taken })
    }

    func testDiscardedWhileItsPhotoUploaded() async {
        waiting = false
        var signed = false
        let outcome = await run(sign: { signed = true; return "event" })
        XCTAssertEqual(outcome, .discarded)
        XCTAssertFalse(signed, "the signer isn't asked for a post nobody wants")
        XCTAssertEqual(sent, [])
    }

    func testDiscardedWhileTheSignerWasThinking() async {
        let outcome = await run(sign: { self.waiting = false; return "event" })
        XCTAssertEqual(outcome, .discarded)
        XCTAssertEqual(sent, [])
    }

    func testAPostStillWaitingGoesOut() async {
        let outcome = await run()
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(sent, ["event"])
    }

    func testDiscardedOnceItHadGoneOutStillCountsAsSent() async {
        let outcome = await QueuedPostDelivery.run(isWaiting: { self.waiting }, sign: { "event" }, isRightAccount: { _ in true },
                                                   send: { self.sent.append($0); self.waiting = false; return true })
        XCTAssertEqual(outcome, .sent)
    }

    func testWhatIsHeldForAnotherTry() async {
        let unsigned = await run(sign: { nil })
        let wrong = await run(right: false)
        XCTAssertEqual([unsigned, wrong], [.notSigned, .wrongAccount])
        XCTAssertEqual(sent, [])
        let refused = await run(taken: false)
        XCTAssertEqual(refused, .notTaken)
    }

    func testTheQueueSendsOnlyThroughIt() throws {
        let attempt = try AppSource.part(of: "Services/MediaPostQueue.swift", from: "private func attempt(", to: "private func update(")
        let delivery = try XCTUnwrap(attempt.range(of: "QueuedPostDelivery.run(isWaiting: { self.isWaiting(id) }"))
        for call in ["mineAndSignEventAsync(", "postEvent(event)", "StrictRelayPost.accepted("] {
            XCTAssertEqual(attempt.components(separatedBy: call).count, 2, call)
            XCTAssertLessThan(delivery.lowerBound, try XCTUnwrap(attempt.range(of: call)).lowerBound, call)
        }
    }
}
