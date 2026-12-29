import Foundation

/// The split tags (`zap`) of the Nostr songs handed to the player, by song
/// address: the player keeps only the address, and Now Playing's Zap,
/// boosts and streaming sats need the split. Filled where a Nostr song starts playing.
@MainActor
enum NostrSongZapTags {
    private static var byAddress: [String: [[String]]] = [:]

    static func remember(_ tracks: [NostrTrack]) {
        for t in tracks { byAddress[t.address] = t.zapTags }
    }

    /// The song's split tags; empty when it has none or was never seen.
    static func tags(for address: String) -> [[String]] {
        byAddress[address] ?? []
    }
}
