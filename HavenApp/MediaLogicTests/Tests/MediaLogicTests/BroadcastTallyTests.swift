import XCTest
@testable import MediaLogic

final class BroadcastTallyTests: XCTestCase {
    func testFirstAcceptDecidesAccepted() {
        var t = BroadcastTally(relayCount: 3)
        XCTAssertNil(t.record(relay: "a", success: false, message: "blocked: no"))
        XCTAssertEqual(t.record(relay: "b", success: true, message: ""), .accepted)
        // Decided once; a later refusal can't flip it.
        XCTAssertNil(t.record(relay: "c", success: false, message: "timeout"))
        XCTAssertEqual(t.outcome, .accepted)
    }

    func testRefusedOnlyWhenEveryRelayAnswered() {
        var t = BroadcastTally(relayCount: 2)
        XCTAssertNil(t.record(relay: "a", success: false, message: "timeout"))
        XCTAssertNil(t.outcome)
        XCTAssertEqual(t.record(relay: "b", success: false, message: "connection failed"), .refused)
    }

    func testRepeatedAnswerFromOneRelayCountsOnce() {
        var t = BroadcastTally(relayCount: 2)
        XCTAssertNil(t.record(relay: "a", success: false, message: "timeout"))
        XCTAssertNil(t.record(relay: "a", success: false, message: "timeout"))
        XCTAssertNil(t.outcome)
    }

    func testDuplicateCountsAsAccepted() {
        var t = BroadcastTally(relayCount: 2)
        XCTAssertEqual(t.record(relay: "a", success: false, message: "duplicate: already have this event"), .accepted)
    }

    func testNoRelaysIsRefused() {
        XCTAssertEqual(BroadcastTally(relayCount: 0).outcome, .refused)
    }

    /// A line that drops after the send isn't "never reached": the relay may have the event.
    func testADropAfterTheSendIsNoAnswer() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: app.appendingPathComponent("HavenApp/Services/Nostr/NostrService+Broadcast.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("client.send(text: str)\n                        sent = true"))
        XCTAssertTrue(text.contains("onRelayResult?(urlStr, false, sent ? \"timeout\" : \"connection failed\")"))
    }
}
