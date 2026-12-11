import Foundation
import os

/// Timing lines for the relay-loading bench (lane A-L, twin of Android's
/// `relayloading/LoadTiming.kt`): the same run before and after reads them
/// with `log show --predicate 'category == "LoadTiming"'`. Cheap: a clock
/// read and, a few times per process or per thread open, one log line.
enum LoadTiming {
    private static let log = Logger(subsystem: "com.havenapp.relay", category: "LoadTiming")
    private static let lock = NSLock()
    /// The sources ("snapshot", "relays") that have put notes on screen.
    private static var firstFeed = Set<String>()
    private static let marks: [Int] = [5_000, 10_000, 20_000]
    private static var marked = Set<Int>()
    /// Thread opens, by thread root id, and the replies seen since.
    private static var threadOpens: [String: Date] = [:]
    private static var threadSeen: [String: Set<String>] = [:]

    /// Milliseconds since this process started.
    static func sinceStart() -> Int { StartupMarks.ms(since: StartupMarks.processStart) }

    /// The feed put `count` notes on screen, from `via`: the disk snapshot
    /// at launch, or the relays' first batches.
    static func feedPublished(count: Int, via: String = "relays") {
        guard count > 0 else { return }
        let t = sinceStart()
        lock.lock()
        let first = firstFeed.insert(via).inserted
        let due = marks.filter { t >= $0 && !marked.contains($0) }
        marked.formUnion(due)
        lock.unlock()
        if first { log.notice("feed first notes at \(t, privacy: .public) ms n=\(count, privacy: .public) via=\(via, privacy: .public)") }
        for m in due {
            log.notice("feed at \(m / 1000, privacy: .public)s: n=\(count, privacy: .public) (t=\(t, privacy: .public) ms)")
        }
    }

    /// A thread page asked for its replies.
    static func threadOpened(_ rootId: String) {
        lock.lock()
        threadOpens[rootId] = Date()
        threadSeen[rootId] = []
        lock.unlock()
        log.notice("thread \(rootId.prefix(8), privacy: .public) open at \(sinceStart(), privacy: .public) ms")
    }

    /// Each new reply that reached the thread page: the first 20 per open,
    /// with the time since the open.
    static func threadReply(_ rootId: String, id: String) {
        lock.lock()
        guard let opened = threadOpens[rootId], var seen = threadSeen[rootId],
              seen.count < 20, seen.insert(id).inserted else { lock.unlock(); return }
        threadSeen[rootId] = seen
        lock.unlock()
        let ms = Int(Date().timeIntervalSince(opened) * 1000)
        log.notice("thread \(rootId.prefix(8), privacy: .public) reply #\(seen.count, privacy: .public) +\(ms, privacy: .public) ms")
    }

    /// The thread page showed its first `replies` replies.
    static func threadReplies(_ rootId: String, replies: Int, via: String) {
        lock.lock()
        let opened = threadOpens[rootId]
        lock.unlock()
        guard let opened else { return }
        let ms = Int(Date().timeIntervalSince(opened) * 1000)
        log.notice("thread \(rootId.prefix(8), privacy: .public) replies +\(ms, privacy: .public) ms n=\(replies, privacy: .public) via=\(via, privacy: .public)")
    }

    /// Any other step worth a line (an engine answer, a fallback).
    static func note(_ text: String) {
        log.notice("\(text, privacy: .public) at \(sinceStart(), privacy: .public) ms")
    }
}
