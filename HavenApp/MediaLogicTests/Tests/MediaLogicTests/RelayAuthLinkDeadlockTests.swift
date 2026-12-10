import XCTest
@testable import MediaLogic

/// The return-to-app freeze (Logen 12-10; LogePhone 0x8BADF00D reports of
/// 12-07 and 12-09, "scene-update watchdog … stuck (deadlock)").
///
/// `register`/`release` used to read each socket's weak link inside the
/// responder's lock. That read holds the link for a moment. When another
/// thread dropped its last reference meanwhile, the link was freed right
/// there, under the lock. Its deinit calls `release`, which takes the same
/// lock again: the thread waits on itself forever. Every caller after it
/// waits too. That includes the main thread, which reads `currentPolicy`
/// from `syncOnForeground` and the profile lookups when the app comes back.
final class RelayAuthLinkDeadlockTests: XCTestCase {
    private let url = "wss://paid.example"

    /// Sockets come and go on many threads, to the same relay, as the feed,
    /// DM and lookup sockets do when the app comes back to the front.
    func testLinksDroppedOnManyThreadsNeverDeadlock() {
        let responder = RelayAuthResponder()
        let recorder = RelayStatusRecorder()
        let url = self.url
        let finished = DispatchSemaphore(value: 0)
        // Its own thread, so a deadlock fails the test instead of hanging it.
        Thread {
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                for _ in 0..<3_000 {
                    var link: RelayAuthLink? = RelayAuthLink(responder: responder, recorder: recorder) { _ in }
                    link?.newSocket(url: url)
                    link = nil
                    _ = link
                }
            }
            finished.signal()
        }.start()
        let result = finished.wait(timeout: .now() + 30)
        XCTAssertEqual(result, .success, "a link freed inside the responder's lock re-entered it")
        // The lock is free again for everyone else (main reads this on return).
        // Not after a deadlock: this read would wait forever too.
        if result == .success { _ = responder.currentPolicy }
    }

    /// A link freed while the responder prunes others still leaves the list
    /// clean: the live link stays, and the dead ones go.
    func testReleaseKeepsLiveLinksAndDropsDeadOnes() {
        let responder = RelayAuthResponder()
        responder.update(.init(account: String(repeating: "a", count: 64), ownKeys: [RelayStatusBook.key(url)],
                               signsSilently: true, canSign: true))
        let recorder = RelayStatusRecorder()
        let kept = RelayAuthLink(responder: responder, recorder: recorder) { _ in }
        kept.newSocket(url: url)
        do {
            let gone = RelayAuthLink(responder: responder, recorder: recorder) { _ in }
            gone.newSocket(url: url)
            XCTAssertEqual(responder.linkCount(url), 2)
        }
        XCTAssertEqual(responder.linkCount(url), 1, "deinit removes the freed link")
        withExtendedLifetime(kept) {}
    }
}
