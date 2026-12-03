import Foundation

/// The topic (#) feed's words when it has no posts. Under the "Unfiltered:
/// people you don't know yet" banner the list is everyone's, so it never
/// says "from people you follow or your network" there
/// (NV_FIRST_RUN_APPLE_2026_12_03 cause 6). Android twin: owed.
enum HashtagFeedEmptyText {
    static let loading = "Finding posts…"

    static func empty(everyone: Bool, screened: Bool) -> String {
        everyone || screened
            ? "No posts in your hashtags yet"
            : "No posts in your hashtags from people you follow or your network yet"
    }

    /// "The shield above shows everyone." only where the shield would change it.
    static func pointsAtShield(everyone: Bool, screened: Bool) -> Bool {
        !everyone && !screened
    }
}
