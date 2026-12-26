import Foundation

extension ListVersion {
    init(_ event: NostrEvent) {
        self.init(id: event.id, pubkey: event.pubkey, kind: event.kind, createdAt: event.created_at,
                  tags: event.tags, content: event.content)
    }
}

extension NostrService {
    @MainActor static func restoreAccountNpub() -> String {
        let config = ConfigService.shared.config
        return config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
    }

    /// Why a restore did not happen, in words for the person.
    enum ListRestoreError: Error {
        case refused(String)
        /// The vault has the new list; every relay refused it.
        case notSent(UnsentList)
        var message: String {
            switch self {
            case .refused(let text): return text
            case .notSent: return UnsentList.notSentMessage
            }
        }
    }

    /// What a restore would change, against the newest list known right now.
    struct ListRestorePreview {
        let current: NostrEvent?
        let comeBack: Set<String>
        let go: Set<String>
        /// The encrypted private part changes too (ListHistory.replacesPrivatePart).
        let replacesPrivate: Bool
    }

    /// The newest copy of `old`'s list, from the account's own relays and the
    /// vault (`vaultNewest`), with the same rule as every list edit
    /// (ListMerge.editBase): nil when there is none anywhere; an error when
    /// it can't be known, so nothing is published over a list never seen.
    func currentList(like old: ListVersion, vaultNewest: NostrEvent?) async -> Result<NostrEvent?, ListRestoreError> {
        let alsoAsk = ListMerge.editLookupAsk(readRelays: ConfigService.shared.config.readRelays)
        let lookup = await lookupNewestReplaceable(kind: old.kind, for: old.pubkey, alsoAsk: alsoAsk,
                                                   dTag: old.kind >= 30000 ? old.d : nil,
                                                   skipAhead: true)
        var held = vaultNewest
        if old.kind == 3 {
            // An unsent list another device replaced isn't the newest, though the vault holds it.
            if UnsentFollowLists.shared.isReplaced(vaultNewest, by: lookup.event, for: old.pubkey) { held = nil }
        }
        switch ListMerge.editBase(lookup, held: held, own: Self.ownListRelays(for: old.pubkey), createdAt: { $0.created_at }) {
        case .list(let event): return .success(event)
        case .none: return .success(nil)
        case .noRelayList: return .failure(.refused(ListMerge.noRelayListMessage))
        case .unknown:
            return .failure(.refused("Not enough of your relays answered, so your newest \(ListShrinkRule.name(old.kind)) can't be checked. Nothing was changed. Try again in a moment."))
        }
    }

    /// Restores `old`, one version of the active account's list the vault
    /// kept, after the person said yes to `preview`. One rule for every list
    /// (RESEARCH/NV_LIST_PROTECTION_PLAN.md, from the PR875 review):
    /// 1. the newest list is fetched again now and must match what the person
    ///    was shown, else nothing is published;
    /// 2. the vault must hold that newest list first, so the restore can be
    ///    undone the same way; if it can't be kept there, nothing is published;
    /// 3. the old tags are signed by the same account, dated after the newest
    ///    (ListMerge.signedAt); kind 3 keeps the newest content;
    /// 4. the vault must accept it, then it goes to the person's relays; it is
    ///    done only once one took it (`.notSent`);
    /// 5. the app's own copy of follows and mutes is reloaded.
    /// Never called without a tap.
    @MainActor
    /// `vaultVersions`: every version of this list the vault holds, newest first.
    func restoreList(_ old: ListVersion, shown preview: ListRestorePreview, vaultVersions: [NostrEvent]) async -> ListRestoreError? {
        let npub = Self.restoreAccountNpub()
        guard Bech32.decode(npub)?.hexString == old.pubkey else {
            return .refused("This list belongs to another account. Switch to it first.")
        }
        let current: NostrEvent?
        switch await currentList(like: old, vaultNewest: vaultVersions.first) {
        case .failure(let error): return error
        case .success(let event): current = event
        }
        guard current?.id == preview.current?.id else {
            return .refused("Your \(ListShrinkRule.name(old.kind)) changed while this was open. Nothing was changed; look again and retry.")
        }
        if let current, current.id == old.id {
            return .refused("This version is already your newest \(ListShrinkRule.name(old.kind)).")
        }
        if let current, !vaultVersions.contains(where: { $0.id == current.id }) {
            guard await VaultSocket.publish(current) else {
                return .refused("Your vault couldn't keep a copy of your newest \(ListShrinkRule.name(old.kind)), so the restore couldn't be undone. Nothing was changed.")
            }
        }
        let (tags, content) = ListHistory.restored(old, current: current.map(ListVersion.init))
        let now = Int64(Date().timeIntervalSince1970)
        guard let signed = await signEventAsync(kind: old.kind, content: content, tags: tags, signAsNpub: npub,
                                                notBefore: ListMerge.signedAt(now: now, base: current?.created_at)),
              signed.pubkey == old.pubkey else {
            return .refused("The list couldn't be signed. Nothing was changed.")
        }
        guard Self.restoreAccountNpub() == npub else {
            return .refused("You switched accounts during the restore. Nothing was changed.")
        }
        guard await VaultSocket.publish(signed) else {
            return .refused("Your vault refused the restored \(ListShrinkRule.name(old.kind)). Nothing was sent to your relays.")
        }
        // postEvent sends through the active account's relays: still this one?
        guard Self.restoreAccountNpub() == npub else {
            return .refused("You switched accounts during the restore. Your vault kept the restored list; this app didn't send it to your relays. Switch back and check it.")
        }
        return await sendNewVersion(signed, on: current)
    }

    /// Sends a list the vault just took and reloads the app's own copy
    /// meanwhile; `.notSent` when every relay refused it, `.refused` when
    /// another device's newer list replaced it.
    @MainActor
    func sendNewVersion(_ signed: NostrEvent, on base: NostrEvent?) async -> ListRestoreError? {
        if signed.kind == 3 {
            async let sent = FeedService.sendNewContactList(signed, on: base)
            await FeedService.shared.refreshContactList()
            switch await sent {
            case .sent: return nil
            case .notSent(let list): return .notSent(list)
            case .replaced: return .refused(UnsentList.message(.replaced, kind: 3))
            }
        }
        if signed.kind == 10000 { MuteListStore.shared.ingest(signed) }
        return await postAndWait(signed) ? nil : .notSent(UnsentList(signed, on: base))
    }
}
