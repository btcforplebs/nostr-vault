import XCTest
@testable import MediaLogic

/// Group chats fold messages from outside your web behind Reveal (Logen 2026-12-08).
final class GroupWebFoldTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let alt = String(repeating: "b", count: 64)
    private let friend = String(repeating: "c", count: 64)
    private let hop3 = String(repeating: "d", count: 64)
    private let stranger = String(repeating: "e", count: 64)
    private let blocked = String(repeating: "f", count: 64)

    private var web: WebGate.Web {
        WebGate.Web(own: [me, alt], web: [friend], loose: [hop3], blocked: [blocked],
                    mutes: MuteList(publicTags: [["word", "airdrop"]]))
    }

    private func fold(_ sender: String, fromMe: Bool = false, text: String = "hi",
                      revealed: Set<String> = [], in gate: WebGate.Web? = nil) -> GroupWebFold.Fold {
        GroupWebFold.fold(id: "m1", sender: sender, fromMe: fromMe, content: text, replyTo: nil,
                          in: gate ?? web, me: me, revealed: revealed)
    }

    func testYouAndYourWebShow() {
        XCTAssertEqual(fold(me, fromMe: true), .shown)
        XCTAssertEqual(fold(alt), .shown, "another of your accounts")
        XCTAssertEqual(fold(friend), .shown)
    }

    func testOutsideAndHop3Fold() {
        XCTAssertEqual(fold(stranger), .outside)
        XCTAssertEqual(fold(hop3), .outside, "a chat has no hop-3 ration: it folds")
    }

    func testBlockedAndMutedFoldWithTheirOwnLabel() {
        XCTAssertEqual(fold(blocked), .blocked)
        XCTAssertEqual(fold(friend, text: "free airdrop"), .blocked)
    }

    func testRevealIsPerMessage() {
        XCTAssertEqual(fold(stranger, revealed: ["m1"]), .shown)
        XCTAssertEqual(fold(stranger, revealed: ["m2"]), .outside)
        XCTAssertEqual(fold(blocked, revealed: ["m1"]), .shown)
    }

    func testFailsClosedWithNoGraph() {
        let empty = WebGate.Web(own: [me], web: [])
        XCTAssertEqual(fold(friend, in: empty), .outside)
        XCTAssertEqual(fold(me, in: empty), .shown)
    }

    func testLabels() {
        XCTAssertEqual(GroupWebFold.label(.outside, hasText: true, photos: 0, videos: 0), "Message from outside your web")
        XCTAssertEqual(GroupWebFold.label(.outside, hasText: false, photos: 1, videos: 0), "Photo from outside your web")
        XCTAssertEqual(GroupWebFold.label(.outside, hasText: true, photos: 2, videos: 1),
                       "2 photos, video and message from outside your web")
        XCTAssertEqual(GroupWebFold.label(.blocked, hasText: false, photos: 0, videos: 0),
                       "Message from someone blocked or muted")
    }

    func testOutsideLineNeverCarriesFoldedWords() {
        XCTAssertEqual(GroupWebFold.outsideLine(.shown, content: "see you there", hasText: true, photos: 0, videos: 0),
                       "see you there")
        XCTAssertEqual(GroupWebFold.outsideLine(.outside, content: "buy my coin", hasText: true, photos: 1, videos: 0),
                       "Photo and message from outside your web")
        XCTAssertEqual(GroupWebFold.outsideLine(.blocked, content: "hi", hasText: true, photos: 0, videos: 0),
                       "Message from someone blocked or muted")
    }
}
