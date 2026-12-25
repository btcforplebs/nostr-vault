import Combine
import Foundation

/// The photos, videos and links a composer is still reading: from Photos
/// (iCloud can take a while), the clipboard or the web. They are not
/// attachments yet, so without this count Post sent the note without them,
/// and one that arrived after the composer closed was uploaded anyway.
@MainActor
final class PickedLoads: ObservableObject {
    /// How many are still being read.
    @Published private(set) var open = 0
    /// The composer is gone: what arrives now is dropped, not attached.
    private(set) var isClosed = false

    private var failures = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Called the moment something is picked, before any of it is read.
    func begin() { open += 1 }

    /// The read ended, one way or the other.
    func end(failed: Bool = false) {
        open = max(0, open - 1)
        if failed { failures += 1 }
        if open == 0 { release() }
    }

    /// Waits for everything still being read. False when one of them could
    /// not be read, or the composer closed: the post must not go out without it.
    func allArrived() async -> Bool {
        let before = failures
        while open > 0, !isClosed {
            await withCheckedContinuation { waiting.append($0) }
        }
        return failures == before && !isClosed
    }

    func close() {
        isClosed = true
        release()
    }

    /// On screen again (another screen only covered it).
    func reopen() { isClosed = false }

    private func release() {
        let ready = waiting
        waiting = []
        ready.forEach { $0.resume() }
    }
}
