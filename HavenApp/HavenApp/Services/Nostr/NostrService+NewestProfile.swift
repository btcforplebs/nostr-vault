import Foundation

extension NostrService {
    /// Asks the account's own relays and the profile indexers for `pubkey`'s
    /// newest kind 0 and keeps it in `profiles` when it is newer than the one
    /// held. Edit Profile and the lightning address card open from
    /// `profiles`, which can hold an older copy one relay still serves
    /// (2026-12-15: a lud16 change "didn't save" on screen). Returns the
    /// profile held afterwards.
    @MainActor
    func refreshNewestProfile(_ pubkey: String, timeout: TimeInterval = 6) async -> FeedProfile? {
        guard !pubkey.isEmpty else { return nil }
        let relays = RelayConfiguration.profileLookupRelays(
            ownerRelays: (outboxRelays[pubkey] ?? []) + (relayLists[pubkey] ?? []))
        let lookup = await lookupNewestReplaceable(kind: 0, for: pubkey, alsoAsk: relays, timeout: timeout)
        if let event = lookup.event,
           let result = ProfileRepository.parseMetadataContent(event.content, pubkey: pubkey,
                                                               existingProfile: profiles[pubkey],
                                                               createdAt: event.created_at) {
            profiles[pubkey] = result.profile
            if result.changed { saveProfilesThrottled() }
        }
        return profiles[pubkey]
    }

    /// `refreshNewestProfile` for someone else: the person being zapped or
    /// whose profile just opened. Their own write relays (kind 10002) are
    /// where a fresh profile is sure to be, so when their list isn't known
    /// yet it is looked up first, on the profile indexers, and kept. Someone
    /// with few relays who changed their lud16 was otherwise read only from
    /// our relays and kept the old one (Logen 2026-12-16). `timeout` is per
    /// step, so a zap waits at most twice it.
    @MainActor
    @discardableResult
    func refreshTargetProfile(_ pubkey: String, timeout: TimeInterval = 6) async -> FeedProfile? {
        guard pubkey.count == 64 else { return profiles[pubkey] }
        if outboxRelays[pubkey] == nil {
            let list = await lookupNewestReplaceable(kind: 10002, for: pubkey,
                                                     alsoAsk: RelayConfiguration.profileIndexerRelays,
                                                     timeout: timeout).event
            // lookupNewestReplaceable only returns a copy signed by `pubkey`.
            if let list, list.pubkey == pubkey {
                applyRelayList(ProfileRepository.parseRelayListTags(list.tags), pubkey: pubkey, createdAt: list.created_at)
            }
        }
        return await refreshNewestProfile(pubkey, timeout: timeout)
    }
}
