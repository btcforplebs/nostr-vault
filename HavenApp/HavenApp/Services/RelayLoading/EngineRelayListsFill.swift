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
    /// Asks the directory for `pubkeys`' lists and files them; `done` runs on
    /// main once they are filed (true) or the old lookup took over (false).
    func relayListsFor(_ pubkeys: [String], done: ((Bool) -> Void)? = nil) {
        let own = ConfigService.shared.allAccountHexes
        let others = Array(Set(pubkeys.map { $0.lowercased() }.filter { $0.count == 64 && !own.contains($0) }))
        for pk in pubkeys where own.contains(pk.lowercased()) { fetchRelayList(for: pk) }
        let missing = others.filter { pk in
            OwnRelayListRefresh.needsFetch(hasInbox: relayLists[pk] != nil, hasDM: dmRelayLists[pk] != nil,
                                           hasOutbox: outboxRelays[pk] != nil, ownAccount: false)
        }
        let asked = missing.filter { !relaysInFlight.contains($0) }
        // Already on its way (another screen asked): false, so a caller that
        // must have the list waits for it its old way.
        guard !asked.isEmpty else { done?(missing.isEmpty); return }
        guard EngineLoads.running else {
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
                done?(true)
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
        for (pk, l) in lists {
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
}
