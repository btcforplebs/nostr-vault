import Foundation

/// The only places an account's relay list (kind 10002) and DM inbox (kind
/// 10050) are published: Save in Settings > Relays (as the active account,
/// #3939), a saved Mac relay address change, and a new account's starter list
/// (Logen 1C). Launch and setup never publish them (Logen 2026-10-31), and
/// adopting an account's own list never does.
/// Mirrors Android `NostrServiceListPublishing.kt`.
extension NostrService {

    /// `account`'s published relay list and DM inbox, for Settings > Relays:
    /// the active account's, not always the owner's (#3939).
    /// A list counts as known when both indexer relays answered or a copy
    /// came back from any relay (`RelayDraft.known`, Logen 98fe1822);
    /// otherwise the cached copy is shown and Save won't publish over it,
    /// unless none was found anywhere and the user confirms.
    @MainActor
    func lookupRelayLists(for account: String) async -> RelayDraft.Published {
        let config = ConfigService.shared.config
        let owner = HavenConfig.relayAccountKey(account)
        guard owner.count == 64 else { return RelayDraft.Published(hasAccount: false) }
        let ask = Array(config.readRelays.prefix(3)) + RelayIndexers.ownListLookups
        let wait = RelayIndexers.ownListTimeout
        let settling = RelayDraft.settlingIndexers
        let grace = RelayIndexers.ownListFoundGrace
        async let relayList = lookupNewestReplaceable(kind: 10002, for: owner, alsoAsk: ask, timeout: wait, endOnceFoundAndAnswered: settling,
                                                      endAfterFound: grace)
        async let dmList = lookupNewestReplaceable(kind: 10050, for: owner, alsoAsk: ask + config.dmInboxRelays(for: owner, cached: dmRelayLists[owner]),
                                                   timeout: wait,
                                                   endOnceFoundAndAnswered: settling, endAfterFound: grace)
        let rl = await relayList
        let dl = await dmList
        // A list signed here that the relays don't send back yet is the
        // newest: a Vault switch just before counts, as its own edits do.
        // Whether the list is known stays the relays' answer alone.
        let relayNow = DesktopVaultListEdit.newest(rl.event, kind: 10002, author: owner)
        let dmNow = DesktopVaultListEdit.newest(dl.event, kind: 10050, author: owner)
        let lists = relayNow.event.map { ProfileRepository.parseRelayListTags($0.tags) }
        let read = lists?.inbox ?? relayLists[owner] ?? []
        let write = lists?.write ?? outboxRelays[owner] ?? []
        // No 10050 found: the last signed copy seen this session (M1), like
        // the 10002 above. Never an empty list standing in for "unknown" when
        // one is held (A2): that took DMs off every Yours row and the next
        // Save wrote it to this device.
        let dms = dmNow.event.map { ProfileRepository.parseDMRelayListTags($0.tags) }
            ?? RelayDraft.cachedDMs(dmRelayLists[owner], signedAt: dmRelayListCreatedAt[owner])
        #if DEBUG
        print("NostrService: relay lists looked up: 10002 \(rl.answered)/\(rl.asked) found=\(rl.event != nil), 10050 \(dl.answered)/\(dl.asked) found=\(dl.event != nil)")
        #endif
        // Entries the screen can't edit (ws://, home network) stay as
        // published; loopback ones are dropped, they never worked for anyone.
        // A desktop Vault's `fipsmesh` tags stay too, last (Desktop Vaults P3).
        let kept = (relayNow.event?.tags.filter {
            $0.count >= 2 && $0[0] == "r" && !RelayDraft.listable($0[1]) && !Self.isLoopbackRelay($0[1])
        } ?? []) + DesktopVaultsLists.meshRelayTags(relayNow.event?.tags ?? [])
        // Desktop Vault entries are their switches' (P4): carried through
        // as published, never rows.
        #if os(iOS)
        let vaults = config.desktopVaultsInEffect
        #else
        // A Mac carries the other Macs' entries too (A1): they are pinned, so
        // they have no row, and Save used to drop them. This Mac's own
        // address stays a normal entry (`ownRelays` in the plan).
        let vaults = RelayDraft.otherVaults(config.desktopVaultsInEffect, ownRelays: config.ownPublicRelays)
        #endif
        let vaultRelays = DesktopVaultsEditing.splitting(relayNow.event?.tags ?? [], in: .relays, vaults: vaults).vault
            .filter { $0[0] == "r" }
        let vaultInboxes = DesktopVaultsEditing.splitting(dmNow.event?.tags ?? [], in: .inbox, vaults: vaults).vault.map { $0[1] }
        let vaultKeys = Set((vaultRelays.map { $0[1] } + vaultInboxes).map(RelayMatrix.key))
        let notVault: (String) -> Bool = { !vaultKeys.contains(RelayMatrix.key($0)) }
        return RelayDraft.Published(
            read: read.filter(RelayDraft.listable).filter(notVault),
            write: write.filter(RelayDraft.listable).filter(notVault),
            dms: dms.filter { !Self.isLoopbackRelay($0) }.filter(notVault),
            relayListKnown: RelayDraft.known(foundAt: rl.event?.created_at, heldSignedAt: relayListCreatedAt[owner], answeredBy: rl.answeredBy),
            dmListKnown: RelayDraft.known(foundAt: dl.event?.created_at, heldSignedAt: dmRelayListCreatedAt[owner], answeredBy: dl.answeredBy),
            relayListNoneFound: RelayDraft.noneFound(found: relayNow.event != nil, heldSignedAt: relayListCreatedAt[owner],
                                                   answeredBy: rl.answeredBy),
            dmListNoneFound: RelayDraft.noneFound(found: dmNow.event != nil, heldSignedAt: dmRelayListCreatedAt[owner],
                                                answeredBy: dl.answeredBy),
            kept: kept,
            vaultRelays: vaultRelays,
            vaultInboxes: vaultInboxes,
            relayListAt: relayNow.event?.created_at,
            dmListAt: dmNow.event?.created_at,
            relayListSignedHere: relayNow.signedHere,
            dmListSignedHere: dmNow.signedHere)
    }

    /// Publishes `tags` as kind 10002 for `npub` (the owner by default), signed after `over`, the date of the
    /// list it replaces. Returns the signed event's created_at, nil when it wasn't signed: a signer that refuses
    /// (another account's bunker, a closed signer app) used to fail silently (#3939).
    /// Called in the lists' line (`DesktopVaultListEdit.inTurn`), so a Vault switch never overlaps it.
    @MainActor
    func publishRelayListTags(_ tags: [[String]], signAsNpub npub: String? = nil, fromDeviceLists: Bool = false,
                              over: Int64?) async -> Int64? {
        let signer = HavenConfig.relayAccountNpub(npub ?? ConfigService.shared.config.ownerNpub)
        guard let hex = Bech32.decode(signer)?.hexString else { return nil }
        guard let event = await signEventAsync(kind: 10002, content: "", tags: tags, signAsNpub: signer,
                                               notBefore: over.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0) }),
              event.pubkey.lowercased() == hex.lowercased() else {
            #if DEBUG
            print("NostrService: Failed to sign Kind 10002 relay list")
            #endif
            return nil
        }
        DesktopVaultListEdit.noteSigned(event)
        // A Save's list (`fromDeviceLists`) is stamped before it is noted:
        // this device's lists already hold what went out, App default rows
        // too, so adopting it must not replace them. Save used to stamp
        // before signing, which a refused sign then kept (#3939).
        if fromDeviceLists { stampOwnRelayListPost(event) }
        noteOwnRelayList(event)
        postEvent(event)
        return event.created_at
    }

    /// Takes a kind 10002 this app just signed as the author's newest list.
    /// Nothing else would: the relays echo it back only to a later fetch, so
    /// until then a new account (or a Save in Settings › Relays) had no own
    /// relays and its first follow was refused (Tron #1467).
    func noteOwnRelayList(_ event: NostrEvent) {
        applyRelayList(ProfileRepository.parseRelayListTags(event.tags), pubkey: event.pubkey, createdAt: event.created_at)
    }

    /// The one place a kind 10002 reaches the caches. Only a list signed by
    /// `pubkey` gets here (the message branch checks the signature; the other
    /// caller signed it). An older list than the one held is ignored.
    func applyRelayList(_ parsed: (inbox: [String], write: [String]), pubkey: String, createdAt: Int64) {
        // Any signed copy counts as a check, even one older than held.
        relayListCheckedAt[pubkey] = Date().timeIntervalSince1970
        if let known = relayListCreatedAt[pubkey], createdAt < known { return }
        relayListCreatedAt[pubkey] = createdAt
        if !parsed.inbox.isEmpty { relayLists[pubkey] = parsed.inbox }
        if !parsed.write.isEmpty { outboxRelays[pubkey] = parsed.write }
        saveProfilesThrottled()
        adoptOwnerRelayList(parsed, pubkey: pubkey, createdAt: createdAt)
    }

    /// An account's own relay list becomes its read and write relays on this
    /// device when it is newer than the last change here (Logen 2026-11-01):
    /// at launch, at setup and whenever a newer one arrives. The starter
    /// relays are only for an account with no list. Never publishes. The
    /// owner's go to the device lists (and the relay); every other account
    /// on this device keeps its own (#3939).
    func adoptOwnerRelayList(_ parsed: (inbox: [String], write: [String]), pubkey: String, createdAt: Int64) {
        let configService = ConfigService.shared
        guard let owner = Bech32.decode(configService.config.ownerNpub)?.hexString else { return }
        guard owner.lowercased() == pubkey.lowercased() else {
            guard configService.allAccountHexes.contains(pubkey.lowercased()) else { return }
            let before = configService.config
            configService.config.adoptRelayList(read: parsed.inbox, write: parsed.write, publishedAt: createdAt, for: pubkey)
            if configService.config != before { configService.save() }
            return
        }
        let before = configService.config
        let changed = configService.config.adoptRelayList(read: parsed.inbox, write: parsed.write, publishedAt: createdAt)
        guard configService.config != before else { return }
        configService.save()
        // The write list is the relay's broadcast list, read at start.
        if changed { RelayProcessManager.shared.applySavedConfig(configService.config) }
        #if DEBUG
        if changed { print("NostrService: Adopted own relay list (\(configService.config.feedRelays.count) read, \(configService.config.blastrRelays.count) write)") }
        #endif
    }

    /// The owner's relay list going out from this app (a Save in Settings >
    /// Relays, a new account's starter list) is already what this device
    /// uses. Its date becomes the last change, so the copy coming back from
    /// the relays isn't adopted over the lists: Save keeps App default rows
    /// that the published list leaves out.
    /// Any account on this device: its own lists are stamped (#3939).
    func stampOwnRelayListPost(_ event: NostrEvent) {
        guard event.kind == 10002 else { return }
        let configService = ConfigService.shared
        let author = event.pubkey.lowercased()
        guard configService.config.isOwnerRelayAccount(author) || configService.allAccountHexes.contains(author) else { return }
        var lists = configService.config.relayLists(for: author)
        guard event.created_at > (lists.relayListUpdatedAt ?? 0) else { return }
        // Another account with no lists here yet (a new account's starter
        // list): what it signed becomes its lists, not just a date.
        if !configService.config.isOwnerRelayAccount(author), lists.read.isEmpty, lists.write.isEmpty {
            let parsed = ProfileRepository.parseRelayListTags(event.tags)
            configService.config.adoptRelayList(read: parsed.inbox, write: parsed.write, publishedAt: event.created_at, for: author)
            configService.save()
            return
        }
        lists.relayListUpdatedAt = event.created_at
        configService.config.setRelayLists(lists, for: author)
        configService.save()
    }

    /// Looks up the owner's newest relay list (kind 10002) and adopts it as
    /// above, and the active account's too when it is another one (#3939).
    /// For launch, setup and an account switch, where nothing may have
    /// fetched it yet.
    @MainActor
    func adoptPublishedRelayList() async {
        let config = ConfigService.shared.config
        for account in [config.ownerNpub] + [config.otherActiveRelayAccount].compactMap({ $0 }) {
            await adoptPublishedRelayList(for: account)
        }
    }

    /// The same for one account.
    @MainActor
    func adoptPublishedRelayList(for account: String) async {
        let hex = HavenConfig.relayAccountKey(account)
        guard hex.count == 64 else { return }
        let lookup = await lookupNewestReplaceable(kind: 10002, for: hex,
                                                   alsoAsk: Array(ConfigService.shared.config.readRelays.prefix(3)) + RelayIndexers.all)
        guard let event = lookup.event else { return }
        applyRelayList(ProfileRepository.parseRelayListTags(event.tags), pubkey: event.pubkey, createdAt: event.created_at)
    }

    /// Publishes exactly `relays` as `account`'s (npub or hex) kind 10050 (#3939: it was
    /// always the owner's). Once signed, the event's created_at becomes that
    /// account's newest DM change; a refused sign leaves the stamp alone and
    /// returns nil. An emptied list goes out empty rather than as the app's
    /// defaults. Loopback entries never go out. `over` and the line it is
    /// called in: as `publishRelayListTags`.
    @MainActor
    func publishDMRelays(_ relays: [String], for account: String, over: Int64?) async -> Int64? {
        let hex = HavenConfig.relayAccountKey(account)
        guard hex.count == 64 else { return nil }
        // Signing takes an npub; a hex key never signs (Tron M1 #3942).
        let signer = HavenConfig.relayAccountNpub(account)
        let tags = relays.filter { !Self.isLoopbackRelay($0) }.map { ["relay", $0] }
        guard let event = await signEventAsync(kind: 10050, content: "", tags: tags, signAsNpub: signer,
                                               notBefore: over.map { ListMerge.signedAt(now: Int64(Date().timeIntervalSince1970), base: $0) }),
              event.pubkey.lowercased() == hex else { return nil }
        DesktopVaultListEdit.noteSigned(event)
        let configService = ConfigService.shared
        var lists = configService.config.relayLists(for: hex)
        if event.created_at > (lists.dmRelaysUpdatedAt ?? 0) {
            lists.dmRelaysUpdatedAt = event.created_at
            configService.config.setRelayLists(lists, for: hex)
            configService.save()
        }
        postEvent(event)
        return event.created_at
    }

    /// `account`'s relay list as last seen, without asking any relay: what
    /// Settings > Relays shows while `lookupRelayLists` runs (perf
    /// review 2026-11-28 #2; Android opens on its cached lists the same way).
    /// Never known, so nothing can be published from it, and the DM inbox is
    /// left unknown and empty: those rows keep this device's DM jobs (A2).
    @MainActor
    func cachedRelayLists(for account: String) -> RelayDraft.Published {
        let config = ConfigService.shared.config
        let owner = HavenConfig.relayAccountKey(account)
        guard owner.count == 64 else { return RelayDraft.Published(hasAccount: false) }
        let vaultKeys = Set(config.desktopVaultWssURLs.map(RelayMatrix.key))
        let notVault: (String) -> Bool = { !vaultKeys.contains(RelayMatrix.key($0)) }
        return RelayDraft.Published(
            read: (relayLists[owner] ?? []).filter(RelayDraft.listable).filter(notVault),
            write: (outboxRelays[owner] ?? []).filter(RelayDraft.listable).filter(notVault))
    }
}
