import Foundation

/// The replies a thread page fetched, kept by the page itself.
///
/// The page also hands its replies to the shared feed, but an account switch
/// swaps that feed under an open thread (the other account's snapshot, or
/// nothing). Without its own copy the replies vanish on a switch and only
/// come back when a switch back restores the old snapshot.
enum ThreadReplyKeep {
    /// `kept` with every note of `incoming` not already in it, in arrival order.
    static func merged(_ kept: [FeedNote], adding incoming: [FeedNote]) -> [FeedNote] {
        var seen = Set(kept.map(\.id))
        var out = kept
        for n in incoming where seen.insert(n.id).inserted { out.append(n) }
        return out
    }
}
