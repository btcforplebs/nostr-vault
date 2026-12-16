import Foundation

/// The only places the owner's relay list (kind 10002) and DM inbox (kind
/// 10050) are published: Save in Settings > Relays, a saved Mac relay
/// address change, and a new account's starter list (Logen 1C). Launch and setup never publish them (Logen
/// 2026-10-31), and adopting the owner's own list never does.
/// Mirrors Android `NostrServiceListPublishing.kt`.
extension NostrService {

    /// The owner's published relay list and DM inbox, for Settings > Relays.
    /// A list counts as known when both indexer relays answered or a copy
    /// came back from any relay (`RelayDraft.known`, Logen 98fe1822);
    /// otherwise the cached copy is shown and Save won't publish over it,
    /// unless none was found anywhere and the user confirms.
    @MainActor
    func lookupOwnerRelayLists() async -> RelayDraft.Published {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString else { return RelayDraft.Published(hasAccount: false) }
        let ask = Array(config.readRelays.prefix(3)) + RelayIndexers.ownListLookups
        let wait = RelayIndexers.ownListTimeout
        let settling = RelayDraft.settlingIndexers
        let grace = RelayIndexers.ownListFoundGrace
        async let relayList = lookupNewestReplaceable(kind: 10002, for: owner, alsoAsk: ask, timeout: wait, endOnceFoundAndAnswered: settling,
                                                      endAfterFound: grace)
        async let dmList = lookupNewestReplaceable(kind: 10050, for: owner, alsoAsk: ask + config.dmInboxRelays, timeout: wait,
                                                   endOnceFoundAndAnswered: settling, endAfterFound: grace)
        let rl = await relayList
        let dl = await dmList
        let lists = rl.event.map { ProfileRepository.parseRelayListTags($0.tags) }
        let read = lists?.inbox ?? relayLists[owner] ?? []
        let write = lists?.write ?? outboxRelays[owner] ?? []
        // No 10050 found: the last signed copy seen this session (M1), like
        // the 10002 above. Never an empty list standing in for "unknown" when
        // one is held (A2): that took DMs off every Yours row and the next
        // Save wrote it to this device.
        let dms = dl.event.map { ProfileRepository.parseDMRelayListTags($0.tags) }
            ?? RelayDraft.cachedDMs(dmRelayLists[owner], signedAt: dmRelayListCreatedAt[owner])
        #if DEBUG
        print("NostrService: relay lists looked up: 10002 \(rl.answered)/\(rl.asked) found=\(rl.event != nil), 10050 \(dl.answered)/\(dl.asked) found=\(dl.event != nil)")
        #endif
        // Entries the screen can't edit (ws://, home network) stay as
        // published; loopback ones are dropped, they never worked for anyone.
        // A desktop Vault's `fipsmesh` tags stay too, last (Desktop Vaults P3).
        let kept = (rl.event?.tags.filter {
            $0.count >= 2 && $0[0] == "r" && !RelayDraft.listable($0[1]) && !Self.isLoopbackRelay($0[1])
        } ?? []) + DesktopVaultsLists.meshRelayTags(rl.event?.tags ?? [])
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
        let vaultRelays = DesktopVaultsEditing.splitting(rl.event?.tags ?? [], in: .relays, vaults: vaults).vault
            .filter { $0[0] == "r" }
        let vaultInboxes = DesktopVaultsEditing.splitting(dl.event?.tags ?? [], in: .inbox, vaults: vaults).vault.map { $0[1] }
        let vaultKeys = Set((vaultRelays.map { $0[1] } + vaultInboxes).map(RelayMatrix.key))
        let notVault: (String) -> Bool = { !vaultKeys.contains(RelayMatrix.key($0)) }
        return RelayDraft.Published(
            read: read.filter(RelayDraft.listable).filter(notVault),
            write: write.filter(RelayDraft.listable).filter(notVault),
            dms: dms.filter { !Self.isLoopbackRelay($0) }.filter(notVault),
            relayListKnown: RelayDraft.known(foundAt: rl.event?.created_at, heldSignedAt: relayListCreatedAt[owner], answeredBy: rl.answeredBy),
            dmListKnown: RelayDraft.known(foundAt: dl.event?.created_at, heldSignedAt: dmRelayListCreatedAt[owner], answeredBy: dl.answeredBy),
            relayListNoneFound: RelayDraft.noneFound(found: rl.event != nil, heldSignedAt: relayListCreatedAt[owner],
                                                   answeredBy: rl.answeredBy),
            dmListNoneFound: RelayDraft.noneFound(found: dl.event != nil, heldSignedAt: dmRelayListCreatedAt[owner],
                                                answeredBy: dl.answeredBy),
            kept: kept,
            vaultRelays: vaultRelays,
            vaultInboxes: vaultInboxes)
    }

    /// Publishes `tags` as kind 10002 for `npub` (the owner by default).
    @MainActor
    func publishRelayListTags(_ tags: [[String]], signAsNpub npub: String? = nil) {
        let signer = npub ?? ConfigService.shared.config.ownerNpub
        guard let hex = Bech32.decode(signer)?.hexString else { return }
        Task {
            guard let event = await signEventAsync(kind: 10002, content: "", tags: tags, signAsNpub: signer),
                  event.pubkey.lowercased() == hex.lowercased() else {
                #if DEBUG
                print("NostrService: Failed to sign Kind 10002 relay list")
                #endif
                return
            }
            noteOwnRelayList(event)
            postEvent(event)
        }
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

    /// The owner's own relay list becomes this device's read and write
    /// relays when it is newer than the last change here (Logen 2026-11-01):
    /// at launch, at setup and whenever a newer one arrives. The starter
    /// relays are only for an account with no list. Never publishes.
    func adoptOwnerRelayList(_ parsed: (inbox: [String], write: [String]), pubkey: String, createdAt: Int64) {
        let configService = ConfigService.shared
        guard let owner = Bech32.decode(configService.config.ownerNpub)?.hexString,
              owner.lowercased() == pubkey.lowercased() else { return }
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
    func stampOwnRelayListPost(_ event: NostrEvent) {
        guard event.kind == 10002 else { return }
        let configService = ConfigService.shared
        guard let owner = Bech32.decode(configService.config.ownerNpub)?.hexString,
              owner.lowercased() == event.pubkey.lowercased(),
              event.created_at > (configService.config.relayListUpdatedAt ?? 0) else { return }
        configService.config.relayListUpdatedAt = event.created_at
        configService.save()
    }

    /// Looks up the owner's newest relay list (kind 10002) and adopts it as
    /// above. For launch and setup, where nothing may have fetched it yet.
    @MainActor
    func adoptPublishedRelayList() async {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString else { return }
        let lookup = await lookupNewestReplaceable(kind: 10002, for: owner,
                                                   alsoAsk: Array(config.readRelays.prefix(3)) + RelayIndexers.all)
        guard let event = lookup.event else { return }
        applyRelayList(ProfileRepository.parseRelayListTags(event.tags), pubkey: event.pubkey, createdAt: event.created_at)
    }

    /// Publishes exactly `relays` as the owner's kind 10050 and stamps it as
    /// the newest change. An emptied list goes out empty rather than as the
    /// app's defaults. Loopback entries never go out.
    @MainActor
    func publishOwnerDMRelays(_ relays: [String]) {
        let configService = ConfigService.shared
        let owner = configService.config.ownerNpub
        guard let hex = Bech32.decode(owner)?.hexString else { return }
        let tags = relays.filter { !Self.isLoopbackRelay($0) }.map { ["relay", $0] }
        configService.config.dmRelaysUpdatedAt = Int64(Date().timeIntervalSince1970)
        configService.save()
        Task {
            guard let event = await signEventAsync(kind: 10050, content: "", tags: tags, signAsNpub: owner),
                  event.pubkey.lowercased() == hex.lowercased() else { return }
            postEvent(event)
        }
    }

    /// The owner's relay list as last seen, without asking any relay: what
    /// Settings > Relays shows while `lookupOwnerRelayLists` runs (perf
    /// review 2026-11-28 #2; Android opens on its cached lists the same way).
    /// Never known, so nothing can be published from it, and the DM inbox is
    /// left unknown and empty: those rows keep this device's DM jobs (A2).
    @MainActor
    func cachedOwnerRelayLists() -> RelayDraft.Published {
        let config = ConfigService.shared.config
        guard let owner = Bech32.decode(config.ownerNpub)?.hexString else { return RelayDraft.Published(hasAccount: false) }
        let vaultKeys = Set(config.desktopVaultWssURLs.map(RelayMatrix.key))
        let notVault: (String) -> Bool = { !vaultKeys.contains(RelayMatrix.key($0)) }
        return RelayDraft.Published(
            read: (relayLists[owner] ?? []).filter(RelayDraft.listable).filter(notVault),
            write: (outboxRelays[owner] ?? []).filter(RelayDraft.listable).filter(notVault))
    }
}
