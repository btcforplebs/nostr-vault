import Foundation

extension NostrService {
    /// Step 2 of postEvent: the event to the inbox (kind 10002 read) relays
    /// of every person it tags, up to InboxTargets' caps. People whose list
    /// isn't known are looked up first, for at most
    /// InboxTargets.unknownListWait; the send then goes without them.
    func sendToTaggedInboxes(_ event: NostrEvent, eventDict: [String: Any]) {
        let people = InboxTargets.people(kind: event.kind, tags: event.tags, selfPubkey: activeHexPubkey)
        guard !people.isEmpty else { return }
        // The author's own broadcast relays get it anyway. broadcastRawEvent
        // waits for each relay's OK: nos.lol, primal, nostr.mom and
        // relay.nostr.net drop an event whose socket closes right after it
        // (measured 2026-10-25, 0 of 4 kept it).
        let alreadySent = ConfigService.shared.config.activeBlastrRelays
        let missing = InboxTargets.unknown(people, inboxes: relayLists)
        let send: () -> Void = { [weak self] in
            guard let self else { return }
            let relays = InboxTargets.relays(for: people, inboxes: self.relayLists, alreadySent: alreadySent)
            #if DEBUG
            print("NostrService: Inbox copies of \(event.id.prefix(8)) for \(people.count) tagged, \(missing.count) looked up: \(relays)")
            #endif
            if !relays.isEmpty { self.broadcastRawEvent(eventDict, to: relays) }
        }
        guard !missing.isEmpty else { send(); return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var alsoAsk = ConfigService.shared.config.readRelays
            for relay in Self.profileIndexRelays where !alsoAsk.contains(relay) { alsoAsk.append(relay) }
            let wait = InboxTargets.unknownListWait
            await withTaskGroup(of: (String, NostrEvent?).self) { group in
                for person in missing {
                    group.addTask { @MainActor [weak self] in
                        let list = await self?.fetchNewestReplaceable(kind: 10002, for: person, alsoAsk: alsoAsk, timeout: wait)
                        return (person, list)
                    }
                }
                for await (person, list) in group {
                    // fetchNewestReplaceable only returns a signed copy.
                    guard let list, list.pubkey.lowercased() == person else { continue }
                    self.applyRelayList(ProfileRepository.parseRelayListTags(list.tags), pubkey: person, createdAt: list.created_at)
                }
            }
            send()
        }
    }
}
