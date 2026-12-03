import Foundation

/// The topic (#) feed while the Fill your feed guide runs: it is where a new
/// account finds people, so strangers stay on top and people already
/// followed get at most `perFollow` posts each, below them. Without the cap
/// one active poster's whole backlog filled the screen after the first
/// follow and hid every new face (NV_FIRST_RUN_APPLE_2026_12_03 cause 4;
/// Logen 2026-12-03 ee12548d). Android twin: GuideTopicOrder.kt (owed).
enum GuideTopicOrder {
    static let perFollow = 2

    /// Whether the guide order applies: the guide is up and 5 isn't reached.
    static func applies(phase: FillYourFeedPhase, follows: Int) -> Bool {
        phase != .off && follows < VaultMeter.goal
    }

    /// `items` in order, keeping at most `limit` per author.
    static func capped<Item>(_ items: [Item], limit: Int = perFollow, author: (Item) -> String?) -> [Item] {
        var counts: [String: Int] = [:]
        return items.filter { item in
            guard let key = author(item)?.lowercased() else { return true }
            counts[key, default: 0] += 1
            return counts[key]! <= limit
        }
    }
}
