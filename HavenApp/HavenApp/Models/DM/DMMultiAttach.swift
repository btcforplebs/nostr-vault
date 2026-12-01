import Foundation

/// Rules for sending several photos and videos in one go in a DM (Logen
/// 2026-12-01): up to 10, each its own NIP-17 kind 15 file message, sent one
/// after another in the order picked so they arrive in that order. A NIP-04
/// chat has no file message and stays at one.
enum DMMultiAttach {
    static let maxItems = 10

    /// How many more may be added to a message that holds `current` already.
    /// NIP-04 takes one, and a new pick replaces it (as before).
    static func room(current: Int, nip04: Bool) -> Int {
        nip04 ? 1 : max(0, maxItems - current)
    }

    /// The part of `incoming` that fits, in its order.
    static func accepted<T>(_ incoming: [T], current: Int, nip04: Bool) -> [T] {
        Array(incoming.prefix(room(current: current, nip04: nip04)))
    }

    /// The timestamp for the next message of a run: now, but always at least
    /// one second after the one before, so a fast run still sorts in order
    /// (a chat sorts by `created_at`, which counts whole seconds).
    static func nextStamp(now: Int64, after last: Int64?) -> Int64 {
        guard let last else { return now }
        return max(now, last + 1)
    }

    /// What the send button says.
    enum SendLabel: Equatable {
        /// The plain arrow: words alone, or a single photo or video.
        case arrow
        /// "Send 5": more than one item waiting.
        case send(Int)
        /// "Retry 2": only items that failed are left.
        case retry(Int)
    }

    static func label(items: Int, failed: Int) -> SendLabel {
        if failed > 0 && failed == items { return .retry(failed) }
        return items > 1 ? .send(items) : .arrow
    }

    /// "Sending 2 of 5…" for a run of more than one; nil for a single item.
    static func progress(index: Int, of total: Int) -> String? {
        total > 1 ? "Sending \(index + 1) of \(total)…" : nil
    }
}
