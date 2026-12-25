import XCTest
@testable import MediaLogic

/// A post no relay took for 7 days left the vault's queue with only a log line.
final class DroppedPostsTests: XCTestCase {
    private let id = String(repeating: "ab", count: 32)
    private let me = String(repeating: "11", count: 32)
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func event(_ id: String, kind: Int = 1, content: String = "Hello", tags: [[String]] = [], at: Int64 = 1_000_000) -> NostrEvent {
        NostrEvent(id: id, pubkey: me, created_at: at, kind: kind, tags: tags, content: content, sig: "")
    }

    /// The exact line haven-go blast_pending.go writes.
    func testTheVaultsLineReachesTheAppWithTheWindowClosedToo() throws {
        var batch = RelayLogParser.BatchedStateUpdate()
        RelayLogParser.collectStateChanges(from: "2026/12/25 10:00:00 WARN 🗑️ dropping a note that never reached a relay id=\(id)", into: &batch)
        XCTAssertEqual(batch.droppedPosts, [id])
        XCTAssertTrue(RelayLogParser.isCritical(batch))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let relay = try String(contentsOf: root.appendingPathComponent("haven-go/blast_pending.go"), encoding: .utf8)
        XCTAssertTrue(relay.contains("🗑️ \(DroppedPosts.marker)\", \"id\", ev.ID"), "the vault's words changed")
    }

    func testOtherDropsAndACutLineAreNotThisOne() {
        XCTAssertNil(DroppedPosts.id(in: "WARN 🗑️ every relay refused a queued note, dropping it id=\(id)"))
        XCTAssertNil(DroppedPosts.id(in: "WARN 🗑️ dropping a note that never reached a relay id=abc"))
    }

    func testItSaysWhichPostUntilItIsSeen() throws {
        var dropped = DroppedPosts()
        dropped.heard([id, id], now: now)
        XCTAssertNil(DroppedPosts.line(dropped.posts), "not known yet which one")
        // Quit before the store answered.
        dropped = try JSONDecoder().decode(DroppedPosts.self, from: JSONEncoder().encode(dropped))
        dropped.read([event(id)], now: now)
        XCTAssertEqual(dropped.posts(of: me.uppercased()).map(\.text), ["Hello"])
        XCTAssertEqual(DroppedPosts.line(dropped.posts), "1 post was never sent")
        XCTAssertTrue(dropped.posts(of: "22").isEmpty, "another account's feed doesn't show it")
        dropped.heard([id], now: now)
        XCTAssertTrue(dropped.unread.isEmpty, "told once")
        dropped.seen([id])
        XCTAssertNil(DroppedPosts.line(dropped.posts))
    }

    func testALikeOrAListIsNotAPost() {
        var dropped = DroppedPosts()
        dropped.heard([id], now: now)
        dropped.read([event(id, kind: 7, content: "+")], now: now)
        XCTAssertEqual(dropped, DroppedPosts())
    }

    func testAnIdTheStoreHasNoPostForIsAskedForAWeek() {
        var dropped = DroppedPosts()
        dropped.heard([id], now: now)
        dropped.read([], now: now.addingTimeInterval(6 * 86_400))
        XCTAssertEqual(Array(dropped.unread.keys), [id])
        dropped.read([], now: now.addingTimeInterval(8 * 86_400))
        XCTAssertTrue(dropped.unread.isEmpty)
    }

    func testWhatItIsCalled() {
        XCTAssertEqual(DroppedPosts.text(of: event(id, kind: 30402, content: "Long text", tags: [["title", "A bike"]])), "A bike")
        XCTAssertEqual(DroppedPosts.text(of: event(id, kind: 20, content: " ")), "A photo or video")
    }
}
