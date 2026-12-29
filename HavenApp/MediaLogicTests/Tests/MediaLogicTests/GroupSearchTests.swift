import XCTest
@testable import MediaLogic

/// Group chats in Messages search. Made-up groups only.
final class GroupSearchTests: XCTestCase {
    private let friend = String(repeating: "c", count: 64)
    private let me = String(repeating: "a", count: 64)
    private var ref: GroupRef {
        guard case .success(let r) = GroupRef.make(relay: "wss://groups.example.org", groupId: "garden", allowLoopbackWS: false)
        else { fatalError("bad ref") }
        return r
    }

    private func message(_ n: Int, _ text: String, tags: [[String]] = []) -> GroupMessage {
        let id = String(repeating: "0", count: 63) + String(n)
        let event = GroupWireEvent(id: id, pubkey: friend, createdAt: n, kind: 9, tags: [["h", "garden"]] + tags, content: text)
        return GroupMessage(event: event, ref: ref, me: me)!
    }

    private func match(_ q: String, name: String = "Café Growers", _ messages: [GroupMessage],
                       isShown: (GroupMessage) -> Bool = { _ in true }) -> GroupSearch.Match? {
        GroupSearch.match(q, name: name, messages: messages, profileName: { _ in nil }, isShown: isShown)
    }

    func testNameMatchesWithoutAccentsAndBeforeMessages() {
        XCTAssertEqual(match("cafe", [message(1, "cafe at nine")]), .name)
        XCTAssertEqual(match("GROW", []), .name)
    }

    func testBlankOrUnknownWordsFindNothing() {
        XCTAssertNil(match("  ", [message(1, "hi")]))
        XCTAssertNil(match("zebra", [message(1, "hi")]))
    }

    func testNewestMessageWithTheWordsWins() {
        let all = [message(1, "rutabaga soup"), message(2, "more Rutabaga"), message(3, "bye")]
        XCTAssertEqual(match("rutabaga", all), .message(all[1], text: "more Rutabaga"))
    }

    func testAFoldedMessageIsNeverFound() {
        let all = [message(1, "rutabaga soup"), message(2, "rutabaga coin")]
        XCTAssertEqual(match("rutabaga", all) { $0.id != all[1].id }, .message(all[0], text: "rutabaga soup"))
        XCTAssertNil(match("rutabaga", all) { _ in false })
    }

    func testAPhotoLinkIsNotSearchedButItsWordsAre() {
        let url = "https://media.example.org/" + String(repeating: "face", count: 16)
        let m = message(1, "look at this\n" + url, tags: [["imeta", "url " + url, "m image/jpeg"]])
        XCTAssertNil(match("face", [m]))
        XCTAssertEqual(match("look", [m]), .message(m, text: "look at this"))
    }

    func testACashuTokenIsNeitherFoundNorShown() {
        let token = "cashuA" + String(repeating: "eyJ0b2tlbiI6", count: 12)
        let m = message(1, "for the seeds " + token)
        XCTAssertNil(match("eyj0b2", [m]))
        guard case .message(_, let text)? = match("seeds", [m]) else { return XCTFail("not found") }
        XCTAssertFalse(text.contains("eyJ0"))
    }
}
