import Foundation

/// Other people's relay lists from the engine's directory (lane A-L): one
/// store of 10002/10050 for everyone, fetched once per 24 h in batches,
/// instead of `fetchRelayList`'s socket per relay per person held 5 s. The
/// answers fill the same maps the old lookup filled (`relayLists` read,
/// `outboxRelays` write, `dmRelayLists` DM), so every reader is unchanged.
/// Twin of Android's `relayloading/EngineRelayLists.kt`.
///
/// This device's own accounts keep the old lookup: adopting the owner's list
/// needs the event's created_at, which the directory doesn't hand back.
extension NostrService {
    /// Asks the directory for `pubkeys`' lists and files them. `done` runs on
    /// main: true once every missing list is filed and nothing else is still
    /// on its way (RelayListsSettled), false when the old lookup has any of
    /// them (an own account, one already in flight, the engine down or
    /// failing), so a caller that must have the list polls for it.
    func relayListsFor(_ pubkeys: [String], done: ((Bool) -> Void)? = nil) {
        let own = ConfigService.shared.allAccountHexes
        let lowered = Set(pubkeys.map { $0.lowercased() }.filter { $0.count == 64 })
        let others = Array(lowered.subtracting(own))
        // Own accounts keep the socket lookup; one that lacked a list makes
        // the answer false, or a DM to it would leave before its 10050.
        var ownPending = 0
        for pk in lowered where own.contains(pk) {
            if OwnRelayListRefresh.needsFetch(hasInbox: relayLists[pk] != nil, hasDM: dmRelayLists[pk] != nil,
                                              hasOutbox: outboxRelays[pk] != nil, ownAccount: true) {
                ownPending += 1
            }
            fetchRelayList(for: pk)
        }
        let missing = others.filter { pk in
            OwnRelayListRefresh.needsFetch(hasInbox: relayLists[pk] != nil, hasDM: dmRelayLists[pk] != nil,
                                           hasOutbox: outboxRelays[pk] != nil, ownAccount: false)
        }
        // Already on its way (another screen asked) stays with that lookup.
        let asked = missing.filter { !relaysInFlight.contains($0) }
        let settled = { (filed: Bool) in
            RelayListsSettled.done(ownPending: ownPending, missing: missing.count, asked: asked.count, engineFiled: filed)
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
            // The directory hands back no date, so it never replaces a list
            // saved with one: its copy may be the older (DMRelayRefresh rule 4).
            if dmRelayListCreatedAt[pk] == nil, DMRelayListDates.shared.listDate(pk) == nil, let dm = l.dm, !dm.isEmpty, dmRelayLists[pk] != dm {
                dmRelayLists[pk] = dm
                changed = true
            }
        }
        if changed { saveProfilesThrottled() }
    }
}
