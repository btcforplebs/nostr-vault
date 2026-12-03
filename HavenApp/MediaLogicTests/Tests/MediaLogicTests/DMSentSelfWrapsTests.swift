import XCTest
@testable import MediaLogic

/// #2948 LOW: the cap on self-copy wrap ids never drops a send still on its
/// way, so its echo always finds its bubble (no second copy shown).
final class DMSentSelfWrapsTests: XCTestCase {
    func testInFlightSendSurvivesTheCap() {
        var wraps = DMSentSelfWraps(cap: 3)
        wraps.record(wrap: "slow", bubble: "bubble-slow")
        for i in 0..<10 {
            wraps.record(wrap: "w\(i)", bubble: "b\(i)")
            wraps.landed("w\(i)")
        }
        XCTAssertEqual(wraps.bubble(for: "slow"), "bubble-slow", "still sending: its echo must find its bubble")
        XCTAssertEqual(wraps.count, 3)
        XCTAssertTrue(wraps.contains("w9"))
        XCTAssertFalse(wraps.contains("w0"), "oldest landed id goes first")
    }

    func testLandedKeepsTheIdButNotTheBubble() {
        var wraps = DMSentSelfWraps(cap: 3)
        wraps.record(wrap: "a", bubble: "bubble-a")
        wraps.landed("a")
        XCTAssertNil(wraps.bubble(for: "a"), "a second copy of the echo takes no bubble")
        XCTAssertTrue(wraps.contains("a"), "its notification is still known as yours")
    }

    func testAllWaitingDropsOnlyTheOldest() {
        var wraps = DMSentSelfWraps(cap: 3)
        for i in 0..<4 { wraps.record(wrap: "w\(i)", bubble: "b\(i)") }
        XCTAssertEqual(wraps.count, 3)
        XCTAssertNil(wraps.bubble(for: "w0"))
        XCTAssertEqual(wraps.bubble(for: "w1"), "b1")
        XCTAssertEqual(wraps.bubble(for: "w3"), "b3")
    }

    func testDefaultCapHoldsAFullSession() {
        var wraps = DMSentSelfWraps()
        wraps.record(wrap: "slow", bubble: "bubble-slow")
        for i in 0..<(DMSentSelfWraps.cap + 50) {
            wraps.record(wrap: "w\(i)", bubble: "b\(i)")
            wraps.landed("w\(i)")
        }
        XCTAssertEqual(wraps.bubble(for: "slow"), "bubble-slow")
        XCTAssertEqual(wraps.count, DMSentSelfWraps.cap)
    }

    /// The table is never cleared whole any more.
    func testNoWholesaleClear() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for file in ["DMService+Sending.swift", "DMService+RoomSending.swift"] {
            let text = try String(contentsOf: app.appendingPathComponent("HavenApp/Services/DM/\(file)"), encoding: .utf8)
            XCTAssertFalse(text.contains("sentSelfWrapIds.removeAll()"), file)
            XCTAssertTrue(text.contains("sentSelfWrapIds.record(wrap:"), file)
        }
    }
}
