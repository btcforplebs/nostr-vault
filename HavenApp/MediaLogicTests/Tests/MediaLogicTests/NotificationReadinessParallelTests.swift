import XCTest
@testable import MediaLogic

/// RT-3: a note alert waits for its note and its author side by side,
/// within `NotificationReadiness.cap`, not one after the other.
final class NotificationReadinessParallelTests: XCTestCase {
    /// Polls like the app does until `readyAfter` has passed, within `timeout`.
    private static func arrives(after readyAfter: TimeInterval, timeout: TimeInterval) async -> Bool {
        let start = Date()
        return await NotificationReadiness.wait(timeout: timeout) { Date().timeIntervalSince(start) >= readyAfter }
    }

    func testNoteAndAuthorWaitSideBySide() async {
        let start = Date()
        _ = await NotificationReadiness.together({ await Self.arrives(after: 0.3, timeout: 3) },
                                                 { await Self.arrives(after: 0.3, timeout: 3) })
        // One after the other this is at least 0.6 s.
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.55)
    }

    /// Tao's Android scenario: note readable after 1.2 s, profile after 1.5 s.
    /// Marker to alert was ~2.75 s one after the other; now the cap.
    func testSlowNoteAndProfileFireAtTheCap() async {
        let cap = NotificationReadiness.cap
        let start = Date()
        let (note, author) = await NotificationReadiness.together(
            { await Self.arrives(after: 1.2, timeout: NotificationReadiness.noteWait(hidesNotes: false)) },
            { await Self.arrives(after: 1.5, timeout: cap) })
        let took = Date().timeIntervalSince(start)
        print("RT-3 marker-to-alert after: \(Int(took * 1000)) ms")
        XCTAssertFalse(note)
        XCTAssertFalse(author)
        XCTAssertLessThan(took, cap + 0.15)
    }

    func testMuteRulesKeepTheFullNoteWait() {
        XCTAssertEqual(NotificationReadiness.noteWait(hidesNotes: true), NotificationReadiness.noteTimeout)
        XCTAssertEqual(NotificationReadiness.noteWait(hidesNotes: false), NotificationReadiness.cap)
    }

    /// The old order, for the before number in the PR (not an assertion of
    /// the app's code): note, then profile, then picture.
    func testBeforeNumberSerial() async {
        let start = Date()
        _ = await Self.arrives(after: 1.2, timeout: NotificationReadiness.noteTimeout)
        _ = await Self.arrives(after: 1.5, timeout: NotificationReadiness.profileTimeout)
        print("RT-3 marker-to-alert before: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
