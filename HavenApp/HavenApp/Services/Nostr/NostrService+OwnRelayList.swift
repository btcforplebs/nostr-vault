import Foundation

extension NostrService {
    /// Looks up `pubkey`'s newest relay list (kind 10002) now, on the app's
    /// write relays and the profile indexes (`OwnRelayListRefresh.indexers`),
    /// and takes a signed one into the caches (`applyRelayList`). Called when
    /// a follow finds no own write relays here, so a list that simply wasn't
    /// cached yet no longer refuses the follow (Logen 2026-12-10).
    @MainActor
    func refreshOwnRelayList(for pubkey: String, timeout: TimeInterval = 4) async -> OwnRelayListRefresh {
        let lookup = await lookupNewestReplaceable(kind: 10002, for: pubkey,
                                                   alsoAsk: OwnRelayListRefresh.indexers, timeout: timeout)
        let parsed = lookup.event.map { ProfileRepository.parseRelayListTags($0.tags) }
        if let list = lookup.event, let parsed {
            // lookupNewestReplaceable only returns a signed copy by `pubkey`.
            applyRelayList(parsed, pubkey: pubkey, createdAt: list.created_at)
        }
        return OwnRelayListRefresh.outcome(write: parsed?.write, confirmedNone: lookup.confirmedNone,
                                           unusable: { Self.isLoopbackRelay($0) || HavenConfig.isDeadRelay($0) })
    }
}
