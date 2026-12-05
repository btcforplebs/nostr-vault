import XCTest

/// MSG-3: the chat looked its conversation up in every conversation on
/// every body, and several times per body (`messages` is read five times).
/// It is resolved once per change of the list, as the chat opens and then
/// as `dmService.$conversations` publishes, and the body reads that.
final class DMThreadConversationTests: XCTestCase {
    func testTheChatResolvesItsConversationOncePerChange() throws {
        let view = try source("HavenApp/Views/DMThreadView.swift")
        let scan = "conversations.first(where: { $0.id == counterpartyPubkey })"
        // Positive control: the scan text is what master's computed property had.
        XCTAssertTrue(scan.contains("first(where:"))
        XCTAssertFalse(view.contains("private var conversation: DMConversation? {"),
                       "no computed lookup the body runs on every read")
        XCTAssertTrue(view.contains("@State private var conversation: DMConversation?"))
        XCTAssertTrue(view.contains(".onReceive(dmService.$conversations) { all in"))
        // Twice: the value it opens with, and each change after.
        XCTAssertEqual(view.components(separatedBy: scan).count - 1, 0)
        XCTAssertEqual(view.components(separatedBy: "DMThreadView.resolve(").count - 1, 2)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
