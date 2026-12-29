import XCTest
@testable import MediaLogic

/// A second post, repost or delete during the countdown used to cancel the
/// first one silently.
final class PendingActionFlushTests: XCTestCase {
    func testASecondActionSendsTheFirstInsteadOfDroppingIt() {
        XCTAssertEqual(PendingActionFlush.decide(hasPending: true, queuedAccount: "aa", activeAccount: "aa"), .sendNow)
    }

    func testNothingPendingNothingToSend() {
        XCTAssertEqual(PendingActionFlush.decide(hasPending: false, queuedAccount: "aa", activeAccount: "aa"), .nothing)
    }

    func testAnActionQueuedByAnotherAccountIsNeverSentAsThisOne() {
        XCTAssertEqual(PendingActionFlush.decide(hasPending: true, queuedAccount: "aa", activeAccount: "bb"), .drop)
    }

    func testAPostBackInDraftsSaysSo() {
        XCTAssertEqual(PendingActionFlush.notSentLabel(.undone, draftKept: true), "Not sent. Kept in Drafts")
        XCTAssertEqual(PendingActionFlush.notSentLabel(.switchedAccounts, draftKept: true),
                       "Not sent: you switched accounts. Kept in Drafts")
        XCTAssertEqual(PendingActionFlush.notSentLabel(.switchedAccounts, draftKept: false), "Not sent: you switched accounts")
    }

    /// Both ways a waiting post is held back by the next tap: Undo, and an
    /// action started right after an account switch.
    func testNoPostIsHeldBackWithoutAWord() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let manager = try String(contentsOf: root.appendingPathComponent("Services/PendingPostManager.swift"), encoding: .utf8)
        let clear = try XCTUnwrap(manager.range(of: "private func clearPrevious()"))
        let end = try XCTUnwrap(manager.range(of: "private func showBanner()"))
        XCTAssertTrue(manager[clear.upperBound..<end.lowerBound].contains("if decision == .drop {"))
        XCTAssertTrue(manager.contains("if let type, draftKept { showNotSent(type, .undone, draftKept: true) }"))
        let pill = try String(contentsOf: root.appendingPathComponent("Views/Components/ZapBanner/PostActionNotificationBanner.swift"), encoding: .utf8)
        XCTAssertTrue(pill.contains("onUndo: { manager.undo() }"))
    }
}
