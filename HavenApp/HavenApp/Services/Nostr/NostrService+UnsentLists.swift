import Foundation

extension NostrService {
    /// Sends `event` and waits for the relays: true once one took it, false
    /// when all refused it. Several quiet tries take up to 40 s or so; no
    /// answer at all by `patience` counts as not taken.
    @MainActor
    func postAndWait(_ event: NostrEvent, patience: TimeInterval = 60) async -> Bool {
        await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            var answered = false
            let finish: (Bool) -> Void = { taken in
                guard !answered else { return }
                answered = true
                answer.resume(returning: taken)
            }
            postEvent(event, onBroadcastOutcome: { finish($0 == .accepted) })
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { finish(false) }
        }
    }

    /// Whether `list` may be sent again, from the relays' newest copy now.
    @MainActor
    func checkUnsent(_ list: UnsentList) async -> UnsentList.Check {
        let event = list.event
        if Self.ownListRelays(for: event.pubkey).isEmpty { _ = await refreshOwnRelayList(for: event.pubkey) }
        let lookup = await lookupNewestReplaceable(
            kind: event.kind, for: event.pubkey, alsoAsk: ListMerge.editLookupAsk(readRelays: ConfigService.shared.config.readRelays),
            dTag: event.kind >= 30000 ? ListVersion(event).d : nil, skipAhead: true)
        let base: ListMerge.EditBase<NostrEvent>
        if event.kind == 3 {
            UnsentFollowLists.shared.seen(lookup.event, for: event.pubkey)
            // A follow's own rules, so a list a follow could sign can be sent.
            let known = ListMerge.freshKeyBase(
                ListMerge.followEditBase(lookup, held: event, own: Self.ownListRelays(for: event.pubkey), createdAt: { $0.created_at }),
                fresh: FreshAccountKeys.isFresh(event.pubkey, kind: 3), lookup: lookup, held: event, createdAt: { $0.created_at })
            base = FollowSendRetry.guideBase(
                known, required: FeedGuideRequiredStore(store: UserDefaultsTutorialStore()).isRequired(account: event.pubkey),
                lookup: lookup, held: event, createdAt: { $0.created_at })
        } else {
            base = ListMerge.editBase(lookup, held: event, own: Self.ownListRelays(for: event.pubkey), createdAt: { $0.created_at })
        }
        return list.check(newest: lookup.event, base: base)
    }

    /// The person's Send again on a list no relay took.
    @MainActor
    func sendAgain(_ list: UnsentList) async -> UnsentList.SendAgain {
        if list.event.kind == 3 { return await FeedService.sendContactListAgain(list) }
        let check = await checkUnsent(list)
        guard Self.isActiveAccount(list.event.pubkey) else { return .otherAccount }
        switch check {
        case .replaced: return .replaced
        case .wait: return .unknown
        case .send: return await postAndWait(list.event) ? .sent : .notSent
        }
    }

    @MainActor static func isActiveAccount(_ hex: String) -> Bool {
        ConfigService.shared.activeAccountHexPubkey.lowercased() == hex.lowercased()
    }
}
