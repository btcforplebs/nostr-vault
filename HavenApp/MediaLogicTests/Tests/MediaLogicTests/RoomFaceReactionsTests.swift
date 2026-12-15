import XCTest
@testable import MediaLogic

/// Voice room reactions on faces (Logen e11876a8): one per person, pops and
/// fades, deduped on sender + nonce, 5 in any 2 s per sender.
final class RoomFaceReactionsTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    private func r(_ e: String, _ n: String?) -> ReactionWire.RoomReaction { .init(emoji: e, nonce: n, custom: nil) }

    func testShowsOnTheSendersFaceThenFades() {
        var f = RoomFaceReactions()
        XCTAssertTrue(f.add(from: a, r("🔥", "1"), mine: false, now: 100))
        XCTAssertEqual(f.live(at: 100)[a]?.emoji, "🔥")
        XCTAssertNil(f.live(at: 100)[b])
        XCTAssertEqual(f.nextFade(at: 100), 100 + RoomFaceReactions.shown)
        XCTAssertNotNil(f.live(at: 100 + RoomFaceReactions.shown - 0.01)[a])
        XCTAssertNil(f.live(at: 100 + RoomFaceReactions.shown)[a], "gone after shown")
        XCTAssertNil(f.nextFade(at: 200), "no timer when nothing is up")
    }

    func testANewOneReplacesAndPopsAgain() {
        var f = RoomFaceReactions()
        f.add(from: a, r("🔥", "1"), mine: false, now: 100)
        let first = f.live(at: 100)[a]!.key
        f.add(from: a, r("🔥", "2"), mine: false, now: 101)
        let second = f.live(at: 101)[a]!
        XCTAssertNotEqual(second.key, first, "the same emoji again pops again")
        XCTAssertEqual(f.nextFade(at: 101), 101 + RoomFaceReactions.shown, "and restarts its fade")
    }

    func testDedupesOnSenderAndNonce() {
        var f = RoomFaceReactions()
        XCTAssertTrue(f.add(from: a, r("🔥", "x"), mine: false, now: 100))
        XCTAssertFalse(f.add(from: a, r("🔥", "x"), mine: false, now: 100.5), "one packet on two topics")
        XCTAssertTrue(f.add(from: b, r("🔥", "x"), mine: false, now: 100.5), "another sender may reuse a nonce")
        XCTAssertTrue(f.add(from: a, r("😂", nil), mine: false, now: 101), "old nv.reaction has no nonce")
        XCTAssertTrue(f.add(from: a, r("😂", nil), mine: false, now: 101.2))
    }

    func testFivePerTwoSecondsPerSender() {
        var f = RoomFaceReactions()
        for i in 0..<5 { XCTAssertTrue(f.add(from: a, r("🔥", "\(i)"), mine: true, now: 100 + Double(i) * 0.1)) }
        XCTAssertFalse(f.allows(a, now: 100.5))
        XCTAssertFalse(f.add(from: a, r("🔥", "5"), mine: true, now: 100.5), "a sixth inside 2 s is dropped")
        XCTAssertTrue(f.add(from: b, r("🔥", "5"), mine: false, now: 100.5), "others are not held back")
        XCTAssertTrue(f.allows(a, now: 102.01))
        XCTAssertTrue(f.add(from: a, r("🔥", "6"), mine: true, now: 102.01))
    }

    func testCustomAndClear() {
        var f = RoomFaceReactions()
        let p = CustomEmoji(shortcode: "p", url: "https://x.org/p.png")
        f.add(from: a, .init(emoji: ":p:", nonce: "1", custom: p), mine: true, now: 1)
        XCTAssertEqual(f.live(at: 1)[a]?.custom, p)
        XCTAssertEqual(f.live(at: 1)[a]?.mine, true)
        f.clear()
        XCTAssertTrue(f.live(at: 1).isEmpty)
        XCTAssertEqual(f.memory.seen, 0)
    }

    func testMemoryStaysBounded() {
        var f = RoomFaceReactions()
        for i in 0..<5000 {
            f.add(from: String(format: "%064x", i), r("🔥", "\(i)"), mine: false, now: Double(i))
        }
        XCTAssertLessThanOrEqual(f.memory.seen, RoomFaceReactions.memoryMax + 1)
        XCTAssertLessThanOrEqual(f.memory.senders, RoomFaceReactions.memoryMax + 1)
    }
}
