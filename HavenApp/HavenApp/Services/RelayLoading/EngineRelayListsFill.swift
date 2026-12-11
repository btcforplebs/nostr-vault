import Foundation

/// Relay lists from the engine's directory (lanes A-L, A-X2): one store of
/// 10002/10050 for everyone, fetched once per 24 h in batches, instead of
/// `fetchRelayList`'s socket per relay per person held 5 s. The answers fill
/// the same maps the old lookup filled (`relayLists` read, `outboxRelays`
/// write, `dmRelayLists` DM), so every reader is unchanged. Twin of
/// Android's `relayloading/EngineRelayLists.kt`.
///
/// This device's own accounts come from the directory too: its answer
/// carries each list's created_at, so they go through `applyRelayList`
/// (the owner's newer list is adopted, an older one ignored). While the
/// engine is down (`EngineFallback`), everyone goes to `fetchRelayList`.
extension NostrService {
    /// Asks the directory for `pubkeys`' lists and files them. `done` runs on
    /// main: true once every missing list is filed and nothing else is still
    /// on its way (RelayListsSettled), false when the old lookup has any of
    /// them (one already in flight, the engine down or failing), so a caller
    /// that must have the list polls for it.
    func relayListsFor(_ pubkeys: [String], done: ((Bool) -> Void)? = nil) {
        let own = ConfigService.shared.allAccountHexes
        let lowered = Set(pubkeys.map { $0.lowercased() }.filter { $0.count == 64 })
        let missing = lowered.filter { pk in
            OwnRelayListRefresh.needsFetch(hasInbox: relayLists[pk] != nil, hasDM: dmRelayLists[pk] != nil,
                                           hasOutbox: outboxRelays[pk] != nil, ownAccount: own.contains(pk))
        }.sorted()
        // Already on its way (another screen asked) stays with that lookup.
        let asked = missing.filter { !relaysInFlight.contains($0) }
        let settled = { (filed: Bool) in
            RelayListsSettled.done(ownPending: 0, missing: missing.count, asked: asked.count, engineFiled: filed)
        }
        guard !asked.isEmpty else { done?(settled(false)); return }
        guard !EngineFallback.active else {
            asked.forEach { fetchRelayList(for: $0) }
            done?(false)
            return
        }
        relaysInFlight.formUnion(asked)
        let started = Date()
        Task.detached(priority: .userInitiated) { [weak self] in
            let lists = await EngineLoads.relayListsFor(asked)
            await MainActor.run {
                guard let self else { return }
                self.relaysInFlight.subtract(asked)
                guard let lists else {
                    // The engine couldn't answer: the relays, the old way.
                    asked.forEach { self.fetchRelayList(for: $0) }
                    done?(false)
                    return
                }
                self.fileDirectoryLists(lists)
                self.fileOwnDirectoryLists(lists)
                LoadTiming.note("relay lists \(asked.count) asked, \(lists.count) known, in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                done?(settled(true))
            }
        }
    }

    /// Files the directory's answers into the lookup maps. The directory keeps
    /// the newest list per person (fresh for 24 h), so it replaces what we
    /// hold, except a 10002 that came in on a socket this session: that one
    /// carries its created_at (`relayListCreatedAt`) and stays.
    func fileDirectoryLists(_ lists: [String: EngineRelayLists]) {
        let now = Date().timeIntervalSince1970
        var changed = false
        // Never an own account: its caches have one writer, applyRelayList
        // (ListSaveRulesTests), which needs the event's created_at.
        let own = ConfigService.shared.allAccountHexes
        for (pk, l) in lists where !own.contains(pk) {
            relayListCheckedAt[pk] = now
            if relayListCreatedAt[pk] == nil {
                if let read = l.read, !read.isEmpty, relayLists[pk] != read { relayLists[pk] = read; changed = true }
                if let write = l.write, !write.isEmpty, outboxRelays[pk] != write { outboxRelays[pk] = write; changed = true }
            }
            if dmRelayListCreatedAt[pk] == nil, let dm = l.dm, !dm.isEmpty, dmRelayLists[pk] != dm {
                dmRelayLists[pk] = dm
                changed = true
            }
        }
        if changed { saveProfilesThrottled() }
    }

    /// Files this device's own accounts' lists from the directory, by their
    /// created_at: the 10002 through `applyRelayList`, the one writer of the
    /// own caches (which also adopts the owner's newer list), the 10050 as a
    /// signed copy would be. The directory keeps only id- and
    /// signature-checked lists (haven-go `verifiedRelayEvent`).
    func fileOwnDirectoryLists(_ lists: [String: EngineRelayLists]) {
        let own = ConfigService.shared.allAccountHexes
        for (pk, l) in lists where own.contains(pk) {
            if l.createdAt > 0 {
                applyRelayList((inbox: l.read ?? [], write: l.write ?? []), pubkey: pk, createdAt: l.createdAt)
            }
            if l.dmCreatedAt > 0,
               RelayDraft.keepsDMList(signed: true, createdAt: l.dmCreatedAt, than: dmRelayListCreatedAt[pk]) {
                dmRelayListCreatedAt[pk] = l.dmCreatedAt
                dmRelayLists[pk] = RelayDraft.heldDMs(afterSigned: l.dm ?? [])
                saveProfilesThrottled()
            }
        }
    }
}
