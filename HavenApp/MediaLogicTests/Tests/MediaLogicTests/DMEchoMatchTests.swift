import XCTest
@testable import MediaLogic

/// B12: your own message returning from the relay replaces its sending
/// bubble however long a remote signer took, and only that bubble.
final class DMEchoMatchTests: XCTestCase {
    private let local = UUID().uuidString
    private let relayID = String(repeating: "ab", count: 32)

    func testTheSendingBubbleIsTheEcho() {
        XCTAssertTrue(DMEchoMatch.isEcho(id: local, isFromMe: true, isFailed: false, sentFor: local))
    }

    func testNeverARelayEventANotSentOneOrSomeoneElses() {
        XCTAssertFalse(DMEchoMatch.isEcho(id: relayID, isFromMe: true, isFailed: false, sentFor: relayID),
                       "already a relay event: a second 'hi' you sent is its own message")
        XCTAssertFalse(DMEchoMatch.isEcho(id: local, isFromMe: true, isFailed: true, sentFor: local))
        XCTAssertFalse(DMEchoMatch.isEcho(id: local, isFromMe: false, isFailed: false, sentFor: local))
    }

    /// #2948 MUST 1: two sends of the same text are two bubbles. The echo of
    /// the first must not take the second (still sending), or the second's
    /// later failure lands on nothing and is lost.
    func testOnlyTheBubbleThatWrapWasSentFor() {
        let second = UUID().uuidString
        XCTAssertFalse(DMEchoMatch.isEcho(id: second, isFromMe: true, isFailed: false, sentFor: local))
        XCTAssertFalse(DMEchoMatch.isEcho(id: local, isFromMe: true, isFailed: false, sentFor: nil),
                       "a copy from another device or an earlier run takes no bubble")
    }

    func testNoTimeWindow() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let wrap = try String(contentsOf: app.appendingPathComponent("HavenApp/Services/DM/DMService+GiftWrap.swift"), encoding: .utf8)
        XCTAssertFalse(wrap.contains("addingTimeInterval(-30)"))
        XCTAssertTrue(wrap.contains("DMEchoMatch.isEcho("))
        XCTAssertTrue(wrap.contains("let sentFor = sentSelfWrapIds.bubble(for: event.id)"))
        XCTAssertTrue(wrap.contains("sentSelfWrapIds.landed(event.id)"))
    }
}
