import Foundation

extension NostrService {
    /// Asks the account's own relays and the profile indexers for `pubkey`'s
    /// newest kind 0 and keeps it in `profiles` when it is newer than the one
    /// held. Edit Profile and the lightning address card open from
    /// `profiles`, which can hold an older copy one relay still serves
    /// (2026-12-15: a lud16 change "didn't save" on screen). Returns the
    /// profile held afterwards.
    @MainActor
    func refreshNewestProfile(_ pubkey: String) async -> FeedProfile? {
        guard !pubkey.isEmpty else { return nil }
        let relays = RelayConfiguration.profileLookupRelays(
            ownerRelays: (outboxRelays[pubkey] ?? []) + (relayLists[pubkey] ?? []))
        let lookup = await lookupNewestReplaceable(kind: 0, for: pubkey, alsoAsk: relays)
        if let event = lookup.event,
           let result = ProfileRepository.parseMetadataContent(event.content, pubkey: pubkey,
                                                               existingProfile: profiles[pubkey],
                                                               createdAt: event.created_at) {
            profiles[pubkey] = result.profile
            if result.changed { saveProfilesThrottled() }
        }
        return profiles[pubkey]
    }
}
