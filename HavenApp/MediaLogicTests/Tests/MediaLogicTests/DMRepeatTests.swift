import XCTest
@testable import MediaLogic

/// One message can come in many gift wraps (one per relay, or sent again).
/// It is one message: one bubble, one unread.
final class DMRepeatTests: XCTestCase {
    private func msg(_ wrap: String, rumor: String?, at t: Double = 100, _ text: String = "ok") -> DMMessage {
        DMMessage(id: wrap, senderPubkey: "s", content: text, timestamp: Date(timeIntervalSince1970: t),
                  isFromMe: false, rumorId: rumor)
    }

    /// As `DMService.processGiftWrap` does for each opened wrap.
    private func receive(_ messages: [DMMessage]) -> [DMConversation] {
        var list: [DMConversation] = []
        for m in messages where !DMRepeat.isRepeat(m, in: list.first?.messages ?? []) {
            DMConversationInsert.add(m, unread: true, to: "p", in: &list)
        }
        return list
    }

    func testAWrapForEachOfSeventeenRelaysIsOneMessage() {
        let list = receive((1...17).map { msg("wrap-\($0)", rumor: "r") })
        XCTAssertEqual(list[0].messages.map(\.id), ["wrap-1"])
        XCTAssertEqual(list[0].unreadCount, 1)
    }

    func testAReadChatStaysReadWhenItsMessageIsSentAgain() {
        var chat = receive([msg("w1", rumor: "r1"), msg("w2", rumor: "r2", at: 200)])[0]
        chat.unreadCount = 0
        XCTAssertTrue(DMRepeat.isRepeat(msg("w3", rumor: "r1"), in: chat.messages))
    }

    func testTheSameWordsTwiceAreTwoMessages() {
        XCTAssertEqual(receive([msg("w1", rumor: "r1"), msg("w2", rumor: "r2")])[0].unreadCount, 2)
    }

    func testMessagesWithoutAnInnerIdAreNeverRepeats() {
        XCTAssertFalse(DMRepeat.isRepeat(msg("w2", rumor: nil), in: [msg("w1", rumor: nil)]))
    }

    /// The part the app runs: the wrap handler asks before it adds.
    func testTheWrapHandlerAsksBeforeItAdds() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let source = try String(contentsOf: app.appendingPathComponent("Services/DM/DMService+GiftWrap.swift"), encoding: .utf8)
        let asks = try XCTUnwrap(source.range(of: "DMRepeat.isRepeat(message"))
        let adds = try XCTUnwrap(source.range(of: "DMConversationInsert.add(message"))
        XCTAssertLessThan(asks.lowerBound, adds.lowerBound)
    }
}
