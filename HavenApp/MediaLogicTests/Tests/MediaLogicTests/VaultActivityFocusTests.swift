import XCTest
@testable import MediaLogic

/// A tapped notification lands on its line in Vault › Vault (Logen 2026-12-07).
final class VaultActivityFocusTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let ann = String(repeating: "b", count: 64)
    private let bob = String(repeating: "c", count: 64)
    private let post = String(repeating: "1", count: 64)
    private let like = String(repeating: "2", count: 64)
    private let reply = String(repeating: "3", count: 64)
    private let repost = String(repeating: "4", count: 64)

    private func event(_ id: String, _ pubkey: String, kind: Int = 1, at: Int64,
                       content: String = "", tags: [[String]] = []) -> VaultActivity.Event {
        VaultActivity.Event(id: id, pubkey: pubkey, kind: kind, createdAt: at, content: content, tags: tags)
    }

    private var lines: [VaultActivity] {
        VaultActivity.build(events: [
            event(post, me, at: 100, content: "mine"),
            event(like, ann, kind: 7, at: 110, content: "+", tags: [["e", post], ["p", me]]),
            event(repost, bob, kind: 6, at: 115, tags: [["e", post], ["p", me]]),
            event(reply, bob, at: 120, content: "hi", tags: [["e", post], ["p", me]]),
        ], owner: me, noteKinds: [1, 6], now: 1_000)
    }

    func testRelayEventTypesOpenTheVaultLineOthersKeepTheirRoutes() {
        for type in ["mention", "reply", "quote", "repost", "reaction", "zap"] {
            XCTAssertTrue(VaultActivityFocus.opensVaultLine(type: type), type)
        }
        for type in ["dm", "giftwrap", "follow", "followers", "group", ""] {
            XCTAssertFalse(VaultActivityFocus.opensVaultLine(type: type), type)
        }
    }

    func testAReplyLandsOnItsOwnLine() {
        XCTAssertEqual(VaultActivityFocus.lineId(in: lines, type: "reply", eventId: reply, targetIds: []), reply)
    }

    func testALikeLandsOnTheFoldedLineForThePostItLiked() {
        let id = VaultActivityFocus.lineId(in: lines, type: "reaction", eventId: like, targetIds: [post])
        XCTAssertEqual(id, VaultActivity.foldId(.reaction, target: post))
        XCTAssertTrue(lines.contains { $0.id == id })
    }

    func testARepostLandsOnTheRepostLineNotTheLikeLine() {
        let id = VaultActivityFocus.lineId(in: lines, type: "repost", eventId: repost, targetIds: [post])
        XCTAssertEqual(id, VaultActivity.foldId(.repost, target: post))
    }

    func testNoMatchingLineFallsBack() {
        let other = String(repeating: "9", count: 64)
        XCTAssertNil(VaultActivityFocus.lineId(in: lines, type: "mention", eventId: other, targetIds: []))
        XCTAssertNil(VaultActivityFocus.lineId(in: lines, type: "reaction", eventId: other, targetIds: [other]))
        // A like's target alone is not the reply line on that post.
        XCTAssertNil(VaultActivityFocus.lineId(in: lines, type: "zap", eventId: other, targetIds: [post]))
    }

    func testTargetAndAuthorComeFromTheCarriedEvent() {
        let json = NotificationNote.encode([
            "id": like, "pubkey": ann, "created_at": 110, "kind": 7,
            "tags": [["e", post], ["p", me]], "content": "+", "sig": "",
        ])!
        let carried: [AnyHashable: Any] = [NotificationNote.eventKey: json]
        XCTAssertEqual(VaultActivityFocus.targetId(type: "reaction", carried: carried), post)
        XCTAssertEqual(VaultActivityFocus.author(carried: carried), ann)
        XCTAssertNil(VaultActivityFocus.targetId(type: "reply", carried: carried))
        XCTAssertNil(VaultActivityFocus.targetId(type: "reaction", carried: [:]))
    }

    func testOnlyTheLandedLineIsMarkedSeen() {
        let seen: Set<String> = [reply]
        XCTAssertFalse(VaultActivityFocus.isUnread(createdAt: 120, since: 100, lineId: reply, seen: seen))
        XCTAssertTrue(VaultActivityFocus.isUnread(createdAt: 110, since: 100, lineId: like, seen: seen))
        XCTAssertFalse(VaultActivityFocus.isUnread(createdAt: 90, since: 100, lineId: like, seen: seen))
    }
}
