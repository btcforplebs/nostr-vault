import Foundation

/// What a fresh lookup of the account's own relay list (kind 10002) says,
/// for a follow tapped while no own write relays are known here
/// (`NostrService.outboxRelays` empty). The app used to refuse such a tap at
/// once with "no relay list", even for an account whose 10002 names four
/// write relays: it was just not in the cache (Logen 2026-12-10, beaaaac2).
enum OwnRelayListRefresh: Equatable {
    /// A signed list with write relays: take it and check the follow list.
    case found(write: [String])
    /// Every relay asked answered and none has a list, or the newest list
    /// names no write relays: the account really has none of its own.
    case none
    /// Not every relay answered: a list may exist. Look again later.
    case unknown

    /// `write`: the write relays of the newest list found, nil when none was
    /// found. `confirmedNone`: every relay asked answered with no list
    /// (ReplaceableLookup.confirmedNone). `unusable`: loopback or dead hosts,
    /// as `ListMerge.ownRelays` drops them.
    static func outcome(write: [String]?, confirmedNone: Bool,
                        unusable: (String) -> Bool) -> OwnRelayListRefresh {
        if let write {
            let usable = ListMerge.ownRelays(published: write, unusable: unusable)
            return usable.isEmpty ? .none : .found(write: write)
        }
        return confirmedNone ? .none : .unknown
    }

    /// Where the lookup asks besides the app's write relays: the profile
    /// indexes, which keep relay lists (the same two a post asks before it
    /// is sent, NostrService+Broadcast).
    static let indexers = ["wss://purplepag.es", "wss://user.kindpag.es"]

    /// Whether a relay-list fetch for `pubkey` still has something to fill.
    /// One of the device's own accounts also needs its write relays: with
    /// only the read and DM lists held, the fetch was skipped for good and
    /// every follow was refused (Logen 2026-12-10).
    static func needsFetch(hasInbox: Bool, hasDM: Bool, hasOutbox: Bool, ownAccount: Bool) -> Bool {
        !hasInbox || !hasDM || (ownAccount && !hasOutbox)
    }
}
