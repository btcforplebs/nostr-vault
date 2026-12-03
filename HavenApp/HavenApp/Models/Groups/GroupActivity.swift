import Foundation

/// "Active recently" in a group (spec RESEARCH/NV_MESSAGES_PRESENCE_2026_12_03.md
/// §4): the people who posted in it in the last 10 minutes, from the
/// messages already loaded. Nothing is sent and nothing new is learned, so
/// it needs no opt-in. Not called "Online": someone reading without posting
/// never shows up. Newest poster first, each once, never yourself.
/// Android twin: data/model/groups/GroupActivity.kt.
enum GroupActivity {
    static let window: TimeInterval = 10 * 60

    static func activeRecently(_ posts: [(pubkey: String, createdAt: Int)], me: String, now: Date = Date()) -> [String] {
        let since = Int(now.timeIntervalSince1970 - window)
        var seen = Set([me.lowercased()])
        return posts
            .filter { $0.createdAt >= since }
            .sorted { $0.createdAt > $1.createdAt }
            .map { $0.pubkey.lowercased() }
            .filter { seen.insert($0).inserted }
    }
}
