import Foundation

/// One desktop Vault switch on one of the owner's public lists: relays
/// (10002), DM inbox (10050) or media servers (10063). PLANS/
/// NV_DESKTOP_VAULTS_PLAN.md §2.4 and §2.5 rule 7.
///
/// Every tap does the same three steps:
/// 1. fetch the newest list from the owner's relays;
/// 2. apply only this Vault's change to it (DesktopVaultsLists.switching);
/// 3. sign it and publish.
///
/// It never republishes a list from this device's copy, so a switch can't
/// drop a Vault entry or a hand-added relay that another device added
/// (Tron M2). When the lookup doesn't settle, nothing is signed and the
/// switch snaps back with `notLoadedMessage`. The settled rule per list is
/// the one its other editors use: 10002 and 10050 need both indexers to
/// answer (RelayDraft.settled), 10063 goes through ListMerge.editBase
/// (as `publishServerList`).
///
/// Edits run one at a time, and each builds on the list the last one signed
/// when no relay sends a newer one: two quick taps used to start from the same
/// list, and the second dropped the first.
///
/// There is no mesh relay (10002 `fipsmesh`) switch yet (Logen, 13:53Z):
/// no caller turns one on. Android twin: `DesktopVaultListEdit.kt` (P6).
enum DesktopVaultListEdit {

    enum Outcome: Equatable {
        case published
        /// The list already read that way: nothing was signed.
        case unchanged
        /// The relays couldn't say which list is newest: nothing was signed.
        case notLoaded
        /// The change would leave the list unusable: nothing was signed.
        case refused(DesktopVaultList)
        /// No signed-in account, the account changed during the lookup, or
        /// the signer said no.
        case notSigned
        /// A delete's unlist stopped part way: these lists already went out
        /// without the Vault, the rest weren't signed (Tron should-fix 5 on
        /// #2511).
        case partlyPublished([DesktopVaultList])

        /// The line the switch shows when it snaps back; nil for a change
        /// that went out or had nothing to do.
        var message: String? {
            switch self {
            case .published, .unchanged: return nil
            case .notLoaded: return DesktopVaultListEdit.notLoadedMessage
            case .refused(let list): return list.refusal
            case .notSigned: return "Your list wasn't signed, so it wasn't changed."
            case .partlyPublished(let lists):
                let names = lists.map(\.name).joined(separator: " and ")
                return "It was taken out of your \(names) list, but the rest wasn't signed."
            }
        }
    }

    @MainActor private static let queue = ListEditQueue()
    @MainActor private static var signed = OwnSignedLists()

    /// Another writer of one of these lists (Media Servers, Save in Relays), in the same line.
    static func inTurn(_ edit: @escaping @MainActor () async -> Void) {
        Task { @MainActor in await queue.run(edit) }
    }

    @MainActor static func noteSigned(_ event: NostrEvent) { signed.note(event) }

    /// The newest of `found` (what the relays sent) and the list signed here,
    /// and whether it is the one signed here.
    @MainActor static func newest(_ found: NostrEvent?, kind: Int, author: String) -> (event: NostrEvent?, signedHere: Bool) {
        let event = signed.newer(than: found, kind: kind, author: author)
        return (event, event != nil && event?.id == signed.held(kind: kind, author: author)?.id)
    }

    static let notLoadedMessage = "Couldn't load your list, try again"

    /// Turns `vault`'s `path` switch on `list` on or off. `done` runs on the
    /// main actor once, with what happened. `vaults`: the Vaults whose
    /// entries count as Vault entries (rules 1 and 2); nil is the Desktop
    /// Vaults list. A Mac editing its own entries passes
    /// `HavenConfig.vaultsWithThisMac` (P8).
    @MainActor
    static func set(_ on: Bool, vault: DesktopVault, path: DesktopVaultPath, list: DesktopVaultList,
                    vaults: [DesktopVault]? = nil,
                    nostr: NostrService = .shared, done: (@MainActor (Outcome) -> Void)? = nil) {
        let vaults = vaults ?? ConfigService.shared.config.desktopVaultsInEffect
        Task { @MainActor in
            let outcome = await edit(list, nostr: nostr) {
                DesktopVaultsLists.switching(on, vault, path: path, in: list, tags: $0, vaults: vaults)
            }
            done?(outcome)
        }
    }

    /// This Mac's address changed: the `old` addresses out and `new` in, in
    /// one edit of `list` (OwnDomainListing).
    @MainActor
    static func replaceWeb(_ old: [String], with new: DesktopVault?, list: DesktopVaultList,
                           vaults: [DesktopVault], nostr: NostrService = .shared) async -> Outcome {
        await edit(list, nostr: nostr) {
            DesktopVaultsLists.replacingWeb(old, with: new, in: list, tags: $0, vaults: vaults)
        }
    }

    /// Fetches the newest list, applies `change` to its tags and publishes.
    @MainActor
    private static func edit(_ list: DesktopVaultList, nostr: NostrService,
                             _ change: @escaping ([[String]]?) -> DesktopVaultListChange) async -> Outcome {
        await queue.run { await editNow(list, nostr: nostr, change) }
    }

    @MainActor
    private static func editNow(_ list: DesktopVaultList, nostr: NostrService,
                                _ change: ([[String]]?) -> DesktopVaultListChange) async -> Outcome {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString.lowercased() else { return .notSigned }
        guard let base = await newest(list, owner: owner, config: config, nostr: nostr) else { return .notLoaded }
        // Never sign one account's list as another's.
        guard sameOwner(owner) else { return .notSigned }
        switch change(base.tags) {
        case .refused(let list):
            return .refused(list)
        case .tags(let tags):
            guard tags != (base.tags ?? []) else { return .unchanged }
            return await publish(tags, list: list, owner: owner, signer: config.ownerNpub, baseAt: base.createdAt, nostr: nostr)
        }
    }

    /// The newest published list's tags for the switches to read (§2.1):
    /// [] when the relays agree there is none, nil when that isn't known.
    @MainActor
    static func current(_ list: DesktopVaultList, nostr: NostrService = .shared) async -> [[String]]? {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString.lowercased() else { return nil }
        guard let base = await newest(list, owner: owner, config: config, nostr: nostr) else { return nil }
        return base.tags ?? []
    }

    /// After a drag: each list whose Vault entries are now out of Desktop
    /// Vaults order is republished with only those entries moved
    /// (DesktopVaultsLists.reordered, rule 2). A list that didn't load is
    /// left as it is; `done` gets the first line worth showing, nil when all
    /// went out or had nothing to move.
    @MainActor
    static func reorder(vaults: [DesktopVault], nostr: NostrService = .shared,
                        done: (@MainActor (String?) -> Void)? = nil) {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString.lowercased() else {
            done?(Outcome.notSigned.message)
            return
        }
        Task { @MainActor in
            let line = await queue.run { () -> String? in
                var line: String?
                for list in DesktopVaultList.allCases {
                    guard let base = await newest(list, owner: owner, config: config, nostr: nostr) else {
                        line = line ?? notLoadedMessage
                        continue
                    }
                    guard let tags = base.tags else { continue }
                    let moved = DesktopVaultsLists.reordered(tags, in: list, vaults: vaults)
                    guard moved != tags, sameOwner(owner) else { continue }
                    let outcome = await publish(moved, list: list, owner: owner, signer: config.ownerNpub,
                                                baseAt: base.createdAt, nostr: nostr)
                    line = line ?? outcome.message
                }
                return line
            }
            done?(line)
        }
    }

    /// Deleting a Vault with "Also take it out of your public lists?"
    /// answered yes (rule 5): every entry of it in all three lists, checked
    /// together, so nothing is signed when any list didn't load or one would
    /// be left unusable. `done` gets `.published` or `.unchanged` when the
    /// lists are clean and the Vault may go.
    @MainActor
    static func remove(_ vault: DesktopVault, nostr: NostrService = .shared,
                       done: @escaping @MainActor (Outcome) -> Void) {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString.lowercased() else {
            done(.notSigned)
            return
        }
        Task { @MainActor in
            done(await queue.run { await removeNow(vault, owner: owner, config: config, nostr: nostr) })
        }
    }

    @MainActor
    private static func removeNow(_ vault: DesktopVault, owner: String, config: HavenConfig,
                                  nostr: NostrService) async -> Outcome {
        var lists: [DesktopVaultList: [[String]]] = [:]
        var bases: [DesktopVaultList: Int64] = [:]
        for list in DesktopVaultList.allCases {
            guard let base = await newest(list, owner: owner, config: config, nostr: nostr) else {
                return .notLoaded
            }
            if let tags = base.tags { lists[list] = tags }
            if let at = base.createdAt { bases[list] = at }
        }
        switch DesktopVaultsLists.removingVault(vault, from: lists) {
        case .failure(let refusal):
            return .refused(refusal.list)
        case .success(let changed):
            guard sameOwner(owner) else {
                return .notSigned
            }
            var outcome: Outcome = .unchanged
            var sent: [DesktopVaultList] = []
            for list in DesktopVaultList.allCases {
                guard let tags = changed[list] else { continue }
                let one = await publish(tags, list: list, owner: owner, signer: config.ownerNpub,
                                        baseAt: bases[list], nostr: nostr)
                if one != .published {
                    return sent.isEmpty ? one : .partlyPublished(sent)
                }
                sent.append(list)
                outcome = .published
            }
            return outcome
        }
    }

    @MainActor
    private static func sameOwner(_ owner: String) -> Bool {
        Bech32.decode(ConfigService.shared.config.ownerNpub)?.hexString.lowercased() == owner
    }

    /// The newest published list: its tags (nil when the relays agree there
    /// is none) and its date. nil when that isn't known.
    @MainActor
    private static func newest(_ list: DesktopVaultList, owner: String, config: HavenConfig,
                               nostr: NostrService) async -> (tags: [[String]]?, createdAt: Int64?)? {
        switch list {
        case .relays, .inbox:
            let ask = list == .relays ? Array(config.readRelays.prefix(3)) + RelayIndexers.all
                                      : config.dmInboxRelays + RelayIndexers.all
            let lookup = await nostr.lookupNewestReplaceable(kind: list.rawValue, for: owner, alsoAsk: ask)
            // Both indexers must answer: a lagging relay's older copy, re-signed, would roll the list back.
            guard RelayDraft.settled(found: lookup.event != nil, answeredBy: lookup.answeredBy) else { return nil }
            let newest = signed.newer(than: lookup.event, kind: list.rawValue, author: owner)
            return (newest?.tags, newest?.created_at)
        case .media:
            let lookup = await nostr.lookupNewestReplaceable(kind: 10063, for: owner,
                                                             alsoAsk: [RelayConfiguration.serverListIndexerRelay],
                                                             skipAhead: true)
            switch ListMerge.editBase(lookup, held: signed.held(kind: 10063, author: owner), own: NostrService.ownListRelays(for: owner),
                                      createdAt: { $0.created_at }) {
            case .list(let event): return (event.tags, event.created_at)
            case .none: return (nil, nil)
            case .unknown, .noRelayList: return nil
            }
        }
    }

    @MainActor
    private static func publish(_ tags: [[String]], list: DesktopVaultList, owner: String, signer: String,
                                baseAt: Int64?, nostr: NostrService) async -> Outcome {
        let notBefore = baseAt.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0) }
        let out = list == .relays ? tags : tags.filter { $0.count < 2 || !NostrService.isLoopbackRelay($0[1]) }
        // Each kind spelled out, for the list sign guard (UserListSignGuardTests).
        let answer: NostrEvent?
        switch list {
        case .relays: answer = await nostr.signEventAsync(kind: 10002, content: "", tags: out, signAsNpub: signer, notBefore: notBefore)
        case .inbox: answer = await nostr.signEventAsync(kind: 10050, content: "", tags: out, signAsNpub: signer, notBefore: notBefore)
        case .media: answer = await nostr.signEventAsync(kind: 10063, content: "", tags: out, signAsNpub: signer, notBefore: notBefore)
        }
        guard let event = answer, event.pubkey.lowercased() == owner else { return .notSigned }
        signed.note(event)
        switch list {
        case .relays:
            nostr.noteOwnRelayList(event)
        case .inbox:
            break
        case .media:
            // Ours is now the newest: Media Servers merges from it next time.
            if nostr.acceptServerListStamp(pubkey: event.pubkey, createdAt: event.created_at, id: event.id,
                                           signedByAuthor: true) {
                nostr.serverLists[event.pubkey] = ProfileRepository.parseServerListTags(event.tags)
            }
        }
        nostr.postEvent(event)
        return .published
    }
}
