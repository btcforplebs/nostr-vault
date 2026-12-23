import Foundation
import Combine
import SwiftUI

extension NostrService {
    /// Blocks (`add`) or unblocks (`remove`) people, by npub, on
    /// `accountNpub`'s kind 10000, a list other clients edit too. Only those
    /// entries change on the newest list: everyone else on it, the muted
    /// words, hashtags and threads, and the rest of the encrypted private
    /// part are kept. An unblock also takes the person out of the private part.
    /// `localBlocks`, this device's blocks after the change, is published
    /// only when the account has no list anywhere. When the list can't be
    /// fetched nothing is published and the person is told why.
    /// `privately`: `add` goes in the encrypted part only, and out of the
    /// public `p` tags. Nothing is kept on this device first, so when it
    /// can't be published the person is told it wasn't saved.
    /// A public change also sends the ones before it that never went out
    /// (`UnpublishedBlocks`), and never puts someone blocked privately in the
    /// public tags (`PublicBlockEdit`).
    @MainActor
    func publishMuteListChange(for accountNpub: String, add: [String] = [], remove: [String] = [], localBlocks: [String],
                               privately: Bool = false) {
        let hexKeys: ([String]) -> [String] = { npubs in
            npubs.compactMap { Bech32.decode($0.trimmingCharacters(in: .whitespacesAndNewlines))?.hexString }
        }
        guard let author = Bech32.decode(accountNpub.trimmingCharacters(in: .whitespacesAndNewlines))?.hexString else { return }
        let action = add.isEmpty ? "Unblock" : "Block"
        let notSaved = privately ? "Private block not saved" : "\(action) saved on this device only"
        let adding = Set(hexKeys(add).map { $0.lowercased() }), removing = Set(hexKeys(remove).map { $0.lowercased() })

        // One kind 10000 edit at a time, each on the list the last one published.
        MuteListEdits.run { [self] in
            guard let start = await muteListEditBase(author: author, localBlocks: hexKeys(localBlocks),
                                                     notSaved: notSaved) else { return }
            let base = start.base, baseAt = start.baseAt
            let config = ConfigService.shared
            var edit = PublicBlockEdit(add: [], remove: adding, alreadyPrivate: [])
            if !privately {
                let waiting = config.config.unpublishedBlocksPerAccount[accountNpub] ?? UnpublishedBlocks()
                // Only a public add can expose a private block; a plain
                // unblock doesn't need the private part opened for this.
                let plain = adding.isEmpty && waiting.blocked.isEmpty && waiting.unblocked.isSubset(of: removing)
                let sealed = plain ? [] : await MuteListStore.shared.privatePubkeys(in: base.content, forHex: author)
                guard let plan = PublicBlockEdit.plan(add: adding, remove: removing, waiting: waiting, sealed: sealed) else {
                    ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                                   message: "\(notSaved): your private blocks couldn't be opened to check. Is your signer connected?",
                                                   tone: .error)
                    return
                }
                edit = plan
                // Blocked privately already: they stay so, and only so.
                if !edit.alreadyPrivate.isEmpty {
                    let known = MuteListStore.shared.privatePubkeys(forAccount: accountNpub)
                    config.config.didBlockPrivately(edit.alreadyPrivate.intersection(known), for: accountNpub)
                    // Not opened on this device yet: blocked here until it is.
                    config.config.willBlockPrivately(edit.alreadyPrivate.subtracting(known), for: accountNpub)
                    config.save()
                }
                if !adding.isEmpty, edit.add.isEmpty, edit.remove.isEmpty { return }
            }
            // A private block goes in the encrypted part. An unblock takes the
            // person out of it too, or reading the published list back blocks
            // them again.
            let content: String
            let privateHex = MuteListStore.shared.privatePubkeys(forAccount: accountNpub)
            let privateEdit = privately
                ? await ListMerge.addingPrivate(
                    content: base.content, add: hexKeys(add),
                    decrypt: { try await MuteListStore.decryptToSelf($0, me: author, nip04: $1) },
                    encrypt: { try await MuteListStore.encryptToSelf($0, me: author, nip04: $1) })
                : await ListMerge.removingPrivate(
                    content: base.content, remove: hexKeys(remove),
                    knownPrivate: hexKeys(remove).contains { privateHex.contains($0.lowercased()) },
                    decrypt: { try await MuteListStore.decryptToSelf($0, me: author, nip04: $1) },
                    encrypt: { try await MuteListStore.encryptToSelf($0, me: author, nip04: $1) })
            switch privateEdit {
            case .content(let edited):
                content = edited
            case .failed:
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                               message: "\(notSaved): your private blocks couldn't be updated",
                                               tone: .error)
                return
            }
            // A private block also comes out of the public tags.
            let tags = ListMerge.edit(name: "p", base: base.tags, add: edit.add.sorted(), remove: edit.remove.sorted())
            guard let event = await signEventAsync(kind: 10000, content: content, tags: tags, signAsNpub: accountNpub,
                                                   notBefore: baseAt.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0) }) else {
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                               message: "\(notSaved): your signer didn't answer",
                                               tone: .error)
                return
            }
            postEvent(event, onBroadcastOutcome: { [self, edit] outcome in
                guard outcome == .refused else { return ownMuteListAccepted(event, for: accountNpub) }
                if privately {
                    ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                                   message: "Private block saved on this device only: no relay accepted your list",
                                                   tone: .error)
                    return
                }
                config.config.blocksRefused(added: edit.add, removed: edit.remove, for: accountNpub)
                config.save()
            })
            if privately { config.config.didBlockPrivately(adding, for: accountNpub) }
            config.config.blockedNpubsLastSyncTimestamp[accountNpub] = event.created_at
            config.save()
            // This device's blocks become the published list, so people
            // another app blocked show as blocked here too.
            applyOwnMuteList(event, signedHere: true)
            #if DEBUG
            print("NostrService: Published Kind 10000 with \(tags.count) tags for \(author.prefix(8))")
            #endif
        }
    }

    /// Signs and posts `kind` for `author`, built by `build` from the newest
    /// published one (nil when there is none). Skips when no relay answered,
    /// since publishing then would overwrite a list this device never saw.
    @MainActor
    /// `skipIfUnchanged`: when the built list is the newest one as it is,
    /// nothing is signed and the newest is returned (nil when there is none).
    /// `dTag`: for an addressable list (kinds 30000-39999), the one at that `d`.
    func publishMergedList(kind: Int, author: String, signAsNpub: String?, dTag: String? = nil, skipIfUnchanged: Bool = false,
                           build: (NostrEvent?) async -> (tags: [[String]], content: String)) async -> NostrEvent? {
        guard !author.isEmpty else { return nil }
        let alsoAsk = ListMerge.editLookupAsk(readRelays: ConfigService.shared.config.readRelays)
        let lookup = await lookupNewestReplaceable(kind: kind, for: author, alsoAsk: alsoAsk, dTag: dTag, skipAhead: true)
        // The newest list, or "none" only when the relays agree there is none:
        // one relay saying none may just not hold it (Logen 2026-10-31).
        let published: NostrEvent?
        switch ListMerge.editBase(lookup, held: nil, own: Self.ownListRelays(for: author), createdAt: { $0.created_at }) {
        case .list(let event): published = event
        case .none: published = nil
        case .noRelayList:
            ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                           message: ListMerge.noRelayListMessage, tone: .error)
            return nil
        case .unknown:
            #if DEBUG
            print("NostrService: Kind \(kind): list not known (\(lookup.answered)/\(lookup.asked) relays answered); not published")
            #endif
            return nil
        }
        let (tags, content) = await build(published)
        // Nothing to change (an empty list is never published over "none").
        if skipIfUnchanged, tags == (published?.tags ?? []), content == (published?.content ?? "") {
            return published
        }
        guard let event = await signEventAsync(kind: kind, content: content, tags: tags, signAsNpub: signAsNpub,
                                               notBefore: published.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0.created_at) }) else {
            #if DEBUG
            print("NostrService: Failed to sign Kind \(kind) list")
            #endif
            return nil
        }
        postEvent(event)
        #if DEBUG
        print("NostrService: Published Kind \(kind) list with \(tags.count) tags for \(author.prefix(8))")
        #endif
        return event
    }

    /// Adds (`on`) or removes one bookmark on `author`'s kind 10003, built on
    /// the newest list the account's own relays agree on (publishMergedList):
    /// every other tag and the encrypted private part go back as they were.
    /// `.saved` holds the newest list after it: the same one when nothing
    /// changed, nil when there is no list and nothing to change (removing from
    /// none). `.failed` when it couldn't be checked or signed, so nothing was
    /// published.
    enum BookmarkPublish { case saved(NostrEvent?), failed }

    @MainActor
    func publishBookmark(_ entry: BookmarkList.Entry, on: Bool, author: String, signAsNpub: String?) async -> BookmarkPublish {
        var unchanged = false
        let event = await publishMergedList(kind: 10003, author: author, signAsNpub: signAsNpub, skipIfUnchanged: true) { published in
            let tags = BookmarkList.toggled(published?.tags ?? [], entry, on: on)
            unchanged = tags == (published?.tags ?? [])
            return (tags, published?.content ?? "")
        }
        if let event { return .saved(event) }
        return unchanged ? .saved(nil) : .failed
    }

    /// Publishes `kind` for `author`: `local` as `name` tags, plus the entries
    /// other clients added. An entry counts as added elsewhere when it is
    /// published but was not in what this device last published (the base in
    /// `ListMerge.Bases`), so a local removal still removes it.
    @MainActor
    private func publishEntryList(kind: Int, name: String, local: [String], author: String, signAsNpub: String?) async {
        let bases = ListMerge.Bases.shared
        let baseKey = "\(kind):\(author)"
        _ = await publishMergedList(kind: kind, author: author, signAsNpub: signAsNpub) { published in
            let base = bases.get(baseKey).map { Set($0.map(ListMerge.key)) }
            let tags = ListMerge.tags(name: name, local: local, published: published?.tags ?? []) { entry in
                base.map { !$0.contains(ListMerge.key(entry)) } ?? true
            }
            bases.put(baseKey, local)
            return (tags, published?.content ?? "")
        }
    }

    /// BUD-03: Publishes a Kind 10063 (User Server List) event advertising Blossom mirrors.
    /// Call whenever blossomMirrors changes (settings, setup wizard).
    /// Pass fipsDetectedNpub when available to include the detected .fips address.
    @MainActor
    /// Keeps the newest 10063 per author (persisted), so a replay is ignored.
    /// `signedByAuthor`: the event's signature was checked and is the pubkey's;
    /// an event that wasn't is refused and never moves the stamp.
    @discardableResult
    func acceptServerListStamp(pubkey: String, createdAt: Int64, id: String, signedByAuthor: Bool) -> Bool {
        var stamps = UserDefaults.standard.dictionary(forKey: Self.serverListStampsKey) as? [String: String] ?? [:]
        let seen = stamps[pubkey].flatMap { s -> (createdAt: Int64, id: String)? in
            let parts = s.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let t = Int64(parts[0]) else { return nil }
            return (t, String(parts[1]))
        }
        guard HomeVaultLogic.keepsServerList(signedByAuthor: signedByAuthor, createdAt: createdAt, id: id, than: seen) else { return false }
        stamps[pubkey] = "\(createdAt):\(id)"
        UserDefaults.standard.set(stamps, forKey: Self.serverListStampsKey)
        return true
    }

    // v2: builds before PR 999 stamped any 10063 a relay sent, signed or not, and
    // a forged far-future created_at would outrank every real list forever. The
    // v1 stamps (and the lists cached with them) are dropped once, in
    // ProfileRepository.loadServerLists, so the next signed list wins again.
    static let serverListStampsKey = "serverListStamps.v2"

    /// What this device put in the owner's 10063 last time (its own servers
    /// and mesh entries), so a removal here removes only those.
    static func serverListManaged(owner: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: "serverListManaged.\(owner)") ?? []
    }

    /// Takes `host` out of every account's managed set, so a later Save
    /// keeps its 10063 entry as another device's. A deleted desktop Vault's
    /// host was managed here before P4 (`activeBlossomMirrors` added it); once
    /// it is no longer a Vault, `notVault` stops filtering it and the merge
    /// would drop it (Tron should-fix 3 on #2511).
    static func forgetManagedServer(host: String, defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("serverListManaged.") {
            guard let urls = defaults.stringArray(forKey: key) else { continue }
            let kept = urls.filter { DesktopVaultsLists.hostKey($0) != host }
            if kept.count != urls.count { defaults.set(kept, forKey: key) }
        }
    }

    /// `meshAdd` / `meshRemove`: `fipsmesh://` entries the owner added or
    /// removed on Media Servers. Nothing else changes the list's mesh
    /// entries: linking or removing a device never does (Logen via Tod,
    /// 2026-11-08), so a publish for a typed server keeps them as they are.
    ///
    /// This Mac's own mesh entry is its "Media over the Mesh" switch
    /// (MacMeshMediaSwitch, Desktop Vaults P8), never added here: a publish
    /// keeps it as published, like any other mesh entry.
    ///
    /// `onResult`: what the publish did (Settings › Media Servers shows it
    /// under Save). Not called when the account changed during the lookup.
    func publishServerList(fipsDetectedNpub: String? = nil, meshAdd: [String] = [], meshRemove: [String] = [],
                           onResult: (@MainActor (ServerListPublishOutcome) -> Void)? = nil) {
        // A desktop Vault's entries are its own switches' (Desktop Vaults P4,
        // DesktopVaultListEdit): this phone neither adds nor drops them here,
        // so a Save never puts back a Vault whose media switch is off.
        let vaultHosts = Set(ConfigService.shared.config.desktopVaultHttpsURLs.compactMap(DesktopVaultsLists.hostKey))
        let notVault: (String) -> Bool = { url in
            url.hasPrefix("fipsmesh://") || DesktopVaultsLists.hostKey(url).map { !vaultHosts.contains($0) } ?? true
        }
        let servers = (ConfigService.shared.config.activeBlossomMirrors(detectedNpub: fipsDetectedNpub) + meshAdd).filter(notVault)
        let owner = activeHexPubkey
        // Merge into the newest list, never replace it (one rule for every
        // phone): another phone's servers and mesh entries stay; only the
        // servers this phone manages change. Public servers first (NIP-F1).
        var ownMesh: String?
        #if os(iOS)
        // This phone's own mesh npub is never listed (and is dropped from an
        // older list that had it): the main node is for the owner's devices.
        ownMesh = FipsMeshService.shared.ownMeshNpub
        #endif
        let managedKey = "serverListManaged.\(owner)"
        let ownMeshNpub = ownMesh, current = servers
        let removed = Set(meshRemove)
        // What this phone manages: its https servers only (mergeServerList).
        let managed = servers.filter { !$0.hasPrefix("fipsmesh://") }

        DesktopVaultListEdit.inTurn { [self] in
            // Read in turn: a Save before this one may have just added to it.
            let previouslyManaged = Set(Self.serverListManaged(owner: owner).filter(notVault))
            // Start from the newest list on the relays, never this phone's
            // cache: when the relays can't say (none answered, or only one said
            // "none"), nothing is published (Logen 2026-10-31).
            let lookup = await lookupNewestReplaceable(kind: 10063, for: owner, alsoAsk: [RelayConfiguration.serverListIndexerRelay], skipAhead: true)
            // The account may have changed during the lookup: never sign one
            // account's servers as another.
            guard owner == activeHexPubkey else { return }
            let existing: [String]
            var baseAt: Int64?
            switch ListMerge.editBase(lookup, held: nil, own: Self.ownListRelays(for: owner), createdAt: { $0.created_at }) {
            case .list(let newest):
                baseAt = newest.created_at
                // lookupNewestReplaceable keeps only events whose author and signature it checked.
                if acceptServerListStamp(pubkey: owner, createdAt: newest.created_at, id: newest.id, signedByAuthor: true) {
                    serverLists[owner] = ProfileRepository.parseServerListTags(newest.tags)
                }
                // A newer list already held here (one this phone just signed) wins.
                existing = serverLists[owner] ?? ProfileRepository.parseServerListTags(newest.tags)
            case .none:
                existing = []
            case .noRelayList:
                #if DEBUG
                print("NostrService: Kind 10063: no relay list of the account's own; not published")
                #endif
                onResult?(.noRelayList)
                return
            case .unknown:
                #if DEBUG
                print("NostrService: Kind 10063: list not known (\(lookup.answered)/\(lookup.asked) relays answered); not published")
                #endif
                onResult?(.listNotKnown(answered: lookup.answered, asked: lookup.asked))
                return
            }
            guard let merged = HomeVaultLogic.mergeServerList(
                existing: existing,
                current: current,
                previouslyManaged: previouslyManaged,
                ownMeshNpub: ownMeshNpub,
                removed: removed
            ) else {
                #if DEBUG
                print("NostrService: No usable Blossom server, skipping Kind 10063 publish")
                #endif
                onResult?(.noPublicServer)
                return
            }
            // Nothing changed: no new signed event on the public relays (kiosk
            // mode republishes on every app switch; readers already hold this).
            if merged == existing {
                UserDefaults.standard.set(managed, forKey: managedKey)
                onResult?(.unchanged)
                return
            }
            let tags = merged.map { ["server", $0] }
            if let event = await signEventAsync(kind: 10063, content: "", tags: tags,
                                                notBefore: baseAt.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0) }),
               event.pubkey.lowercased() == owner.lowercased() {
                DesktopVaultListEdit.noteSigned(event)
                // Ours is now the newest: merge from it next time, even before it echoes back.
                // Signed here, by this account.
                if acceptServerListStamp(pubkey: event.pubkey, createdAt: event.created_at, id: event.id, signedByAuthor: true) {
                    serverLists[event.pubkey] = merged
                }
                UserDefaults.standard.set(managed, forKey: managedKey)
                postEvent(event)
                #if DEBUG
                print("NostrService: Published Kind 10063 server list with \(tags.count) servers")
                #endif
                onResult?(.published)
            } else {
                #if DEBUG
                print("NostrService: Failed to sign Kind 10063 server list")
                #endif
                onResult?(.signFailed)
            }
        }
    }

    /// The relays that decide whether a list edit knows the newest copy
    /// (ListMerge.editBase): the write relays named in `pubkey`'s own kind
    /// 10002, loopback and known-dead hosts dropped (as web relayLists). Never
    /// the app's defaults (config.writeRelays falls back to them, and a new
    /// account's grid starts as them): with no 10002 known here this is empty
    /// and the edit is refused with ListMerge.noRelayListMessage.
    /// lookupNewestReplaceable asks these too. `outboxRelays` only takes a
    /// 10002 signed by its author (applyRelayList).
    static func ownListRelays(for pubkey: String) -> [String] {
        ListMerge.ownRelays(published: shared.outboxRelays[pubkey],
                            unusable: { isLoopbackRelay($0) || HavenConfig.isDeadRelay($0) })
    }

    /// A loopback address means "this machine". Advertising one to the network,
    /// or publishing someone else's DM to one, sends the event to the *sender's*
    /// own relay — the write succeeds, nothing errors, and the recipient never
    /// sees it. Never let one reach a relay list or a publish target.
    static func isLoopbackRelay(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else {
            let lowered = urlString.lowercased()
            return lowered.contains("127.0.0.1") || lowered.contains("localhost") || lowered.contains("[::1]")
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "0.0.0.0"
    }

    /// NIP-51: publishes the owner's blocked relay list (kind 10006), the
    /// relays set to Never connect. Public `relay` tags merged with the ones
    /// other clients added. An empty local list is published too, so
    /// unblocking the last relay clears it.
    func publishBlockedRelayList() {
        let config = ConfigService.shared.config
        let relays = config.blockedRelays.map(HavenConfig.normalizedRelayURL)
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString else { return }
        Task { @MainActor in
            await publishEntryList(kind: 10006, name: "relay", local: relays, author: owner, signAsNpub: config.ownerNpub)
        }
    }

    /// Takes the owner's newest published DM inbox list (kind 10050) when it
    /// is newer than this device's, and the active account's into its own
    /// lists when it is another one (#3939). Never publishes: launch and
    /// setup used to publish this device's list, or the app's defaults when
    /// the account had none, and signed one for every other account too,
    /// without anyone saving anything (Logen 2026-10-31). Only Save in
    /// Settings > Relays publishes it; see `NostrService+RelayListSave`.
    @MainActor
    func adoptPublishedDMRelayList() async {
        let config = ConfigService.shared.config
        for account in [config.ownerNpub] + [config.otherActiveRelayAccount].compactMap({ $0 }) {
            await adoptPublishedDMRelayList(for: account)
        }
    }

    @MainActor
    func adoptPublishedDMRelayList(for account: String) async {
        let configService = ConfigService.shared
        let hex = HavenConfig.relayAccountKey(account)
        guard hex.count == 64 else { return }
        let lookup = await lookupNewestReplaceable(kind: 10050, for: hex,
                                                   alsoAsk: configService.config.dmInboxRelays(for: hex, cached: dmRelayLists[hex]))
        guard let event = lookup.event else { return }
        // A published list can still carry relays that are gone; adopting it
        // would undo the one-time drop of them from the saved config.
        let published = ProfileRepository.parseDMRelayListTags(event.tags)
            .filter { !Self.isLoopbackRelay($0) && !HavenConfig.isDeadRelay($0) }
        let isOwner = configService.config.isOwnerRelayAccount(hex)
        var lists = configService.config.relayLists(for: hex)
        let action = HavenConfig.dmInboxSyncAction(
            local: isOwner ? configService.config.dmInboxRelays : lists.dms,
            localUpdatedAt: lists.dmRelaysUpdatedAt,
            published: published, publishedAt: event.created_at)
        guard action == .adopt else { return }
        if !published.isEmpty {
            lists.dms = published
        }
        lists.dmRelaysUpdatedAt = event.created_at
        configService.config.setRelayLists(lists, for: hex)
        configService.save()
        #if DEBUG
        print("NostrService: Adopted published DM inbox list (\(published.count) relays) for \(hex.prefix(8))")
        #endif
    }
}
