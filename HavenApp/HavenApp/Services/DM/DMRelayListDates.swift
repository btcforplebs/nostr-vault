import Foundation

/// What one lookup of someone's kind 10050 gave: the newest signed list (nil:
/// none found) and how many relays answered.
struct DMRelayLookup {
    var relays: [String]?
    var date: Int64 = 0
    var answered = 0
}

/// The dates of other people's saved message relay lists (DMRelayListStamp),
/// and the lookups that keep the lists current (DMRelayRefresh, issue 4529).
/// The lists themselves stay in `NostrService.dmRelayLists`. This device's
/// own accounts are never kept here: their lists have their own lookup and
/// one writer (`applyRelayList`).
@MainActor
final class DMRelayListDates {
    static let shared = DMRelayListDates()

    private(set) var stamps: [String: DMRelayListStamp]
    private var inFlight: [String: Task<Void, Never>] = [:]

    /// The lookup itself: the app's signed, newest-wins socket lookup. It
    /// never goes through the engine's directory, which keeps a list 24 h.
    var lookup: (String, TimeInterval) async -> DMRelayLookup = { pubkey, timeout in
        await NostrService.shared.lookupDMRelayList(for: pubkey, timeout: timeout)
    }

    init(stamps: [String: DMRelayListStamp] = ProfileRepository.loadDMRelayListDates()) {
        self.stamps = stamps
    }

    private func isOwn(_ pubkey: String) -> Bool { ConfigService.shared.allAccountHexes.contains(pubkey.lowercased()) }

    /// The saved list's own date, for the guards that keep an older or
    /// undated copy from replacing it (rule 4). nil for an own account.
    func listDate(_ pubkey: String) -> Int64? { stamps[pubkey]?.listDate }

    /// A signed 10050 dated `date` was just filed into `dmRelayLists`, over
    /// `held`. Saves both files at once, so a list and its date don't drift.
    func filed(_ pubkey: String, date: Int64, relays: [String], over held: [String]?) {
        guard !isOwn(pubkey) else { return }
        let stamp = DMRelayRefresh.stamp(stamps[pubkey], filing: date, relays: relays, over: held)
        // Every relay sends its copy of the same list: nothing new, nothing to save.
        guard stamp != stamps[pubkey] || relays != (held ?? []) else { return }
        stamps[pubkey] = stamp
        save()
    }

    func forgetAll() {
        stamps = [:]
        save()
    }

    private func save() {
        ProfileRepository.saveDMRelayListDates(stamps)
        ProfileRepository.saveDMRelayLists(NostrService.shared.dmRelayLists)
    }

    /// Rule 1: before a send, looks up the saved lists of `pubkeys` that were
    /// last checked over 24 hours ago or never, all at once, and waits
    /// `DMRelayRefresh.wait` at most. Someone with nothing saved is left to
    /// the send's own first lookup.
    func refreshStale(_ pubkeys: [String]) async {
        let nostr = NostrService.shared
        let now = Date().timeIntervalSince1970
        let stale = Set(pubkeys).filter { pk in
            !isOwn(pk) && (nostr.dmRelayLists[pk] != nil || stamps[pk] != nil)
                && DMRelayRefresh.needsLookup(checkedAt: stamps[pk]?.checkedAt, now: now)
        }
        await withTaskGroup(of: Void.self) { group in
            for pk in stale { group.addTask { await self.lookUp(pk, timeout: DMRelayRefresh.wait) } }
        }
    }

    /// Rule 2: every relay refused the message. Looks `pubkey`'s list up
    /// fresh and returns the relays the same signed message has not been to.
    func untriedRelays(for pubkey: String, tried: [String]) async -> [String] {
        guard !isOwn(pubkey) else { return [] }
        await lookUp(pubkey, timeout: DMRelayRefresh.retryWait)
        return DMRelayRefresh.untried(list: NostrService.shared.dmRelayLists[pubkey] ?? [],
                                      before: stamps[pubkey]?.before ?? [], tried: tried)
    }

    /// One lookup per person at a time: a second send joins the first's.
    private func lookUp(_ pubkey: String, timeout: TimeInterval) async {
        if let running = inFlight[pubkey] { return await running.value }
        let task = Task { [weak self] in
            guard let self else { return }
            let found = await self.lookup(pubkey, timeout)
            self.inFlight[pubkey] = nil
            self.apply(found, to: pubkey)
        }
        inFlight[pubkey] = task
        await task.value
    }

    /// Rules 4 to 6: the newest signed list replaces an older or undated one,
    /// no answer keeps the saved list, and only an answered lookup renews
    /// the check time.
    private func apply(_ found: DMRelayLookup, to pubkey: String) {
        let nostr = NostrService.shared
        guard !isOwn(pubkey) else { return }
        if let relays = found.relays {
            let held = nostr.dmRelayLists[pubkey]
            let heldDate = [nostr.dmRelayListCreatedAt[pubkey], stamps[pubkey]?.listDate].compactMap { $0 }.max()
            if DMRelayRefresh.adopts(date: found.date, relays: relays, heldDate: heldDate, held: held) {
                stamps[pubkey] = DMRelayRefresh.stamp(stamps[pubkey], filing: found.date, relays: relays, over: held)
                nostr.dmRelayListCreatedAt[pubkey] = found.date
                nostr.dmRelayLists[pubkey] = RelayDraft.heldDMs(afterSigned: relays)
            }
        }
        if DMRelayRefresh.renewsCheck(found: found.relays != nil, answered: found.answered) {
            stamps[pubkey, default: DMRelayListStamp()].checkedAt = Date().timeIntervalSince1970
        }
        save()
    }
}
