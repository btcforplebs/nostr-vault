import Foundation

/// Show key backup, restore and export (F4 design §2c, Tron M2/M3/L2/L5).
///
/// - Backup: kind 30078, `d` = `nv-show-key:<show>`, NIP-44 owner→owner
///   (local key or the owner's bunker), signed by the owner, published
///   only to the owner's Vault `/private` relays: this device's and each
///   desktop Vault reachable over HTTPS. Never to a public relay.
/// - Read-back: only a read-back from a Vault on another device makes the
///   show safe to publish (`ShowKeyRules.Safety`); a pairing doesn't.
/// - Restore: never deletes or overwrites a backup. A key the owner's
///   10064/10164 doesn't list is kept and reported (`notInList`).
/// Android twin `data/podcast/ShowKeyBackup.kt`.
@MainActor
enum ShowKeyBackup {
    enum BackupError: Error, Equatable {
        case noKey
        case accountChanged
        case encryptFailed
        case signFailed
    }

    private static let privatePath = "/private"

    // MARK: - Backup

    /// Writes the backup and reads it back from every other Vault it went
    /// to. The publish log in it is the union of this device's and every
    /// earlier backup's (the 30078 is replaceable, so writing only ours
    /// would wipe the other devices' ids: Tron S4 on #3091). A read-back
    /// is recorded in `ShowKeySafetyStore`, which unlocks publishing.
    static func backup(show: String, title: String, owner: String) async throws -> ShowKeyRules.Safety {
        let show = show.lowercased(), owner = owner.lowercased()
        guard ZapPayer.activeAccountHex() == owner else { throw BackupError.accountChanged }
        guard let nsec = ShowKeyStore.nsec(show: show, owner: owner),
              ShowSigner.secretHex(show: show, owner: owner) != nil else { throw BackupError.noKey }
        let vaults = otherVaults()
        for earlier in await earlierPayloads(show: show, owner: owner, vaults: vaults) {
            var log = ShowPublishLog()
            for id in earlier.signed ?? [] { log.add(id) }
            ShowPublishLogStore.merge(log, show: show)
            ShowPublishLogStore.markOwned(show, at: earlier.created_at)
        }
        let payload = ShowKeyRules.BackupPayload(
            nsec: nsec, title: title,
            created_at: ShowPublishLogStore.ownedSince(show) ?? Int64(Date().timeIntervalSince1970),
            signed: ShowPublishLogStore.log(show).ids)
        guard let json = try? JSONEncoder().encode(payload), let plain = String(data: json, encoding: .utf8) else {
            throw BackupError.encryptFailed
        }
        guard ZapPayer.activeAccountHex() == owner else { throw BackupError.accountChanged }
        // Nil unless it opens again to this very key: a bad signer answer must
        // never replace a good backup or make the show count as safe. The
        // check for the key itself catches a signer that hands every text back.
        guard let sealed = await ListMerge.sealed(
            plain, nip04: false,
            decrypt: { try await MuteListStore.decryptToSelf($0, me: owner, nip04: $1) },
            encrypt: { try await MuteListStore.encryptToSelf($0, me: owner, nip04: $1) }),
              !sealed.lowercased().contains("nsec1") else { throw BackupError.encryptFailed }
        guard ZapPayer.activeAccountHex() == owner,
              let event = await NostrService.shared.signEventAsync(
                  kind: 30078, content: sealed, tags: [["d", ShowKeyRules.backupDTag(show: show)]], forceOwner: true),
              event.pubkey.lowercased() == owner else { throw BackupError.signFailed }

        _ = await VaultSocket.publish(event, path: privatePath, timeout: 8)
        var safety = ShowKeyRules.Safety(exported: ShowKeyExport.exported(show, owner: owner),
                                         canReadBack: !vaults.isEmpty)
        for vault in vaults {
            guard await VaultSocket.publish(event, path: privatePath, timeout: 8, base: vault.base) else { continue }
            let back = await VaultSocket.query(path: privatePath, filter: filter(owner: owner, show: show),
                                               timeout: 8, base: vault.base)
            if back?.contains(where: { $0.id == event.id }) == true { safety.readBackFrom.append(vault.name) }
        }
        ShowKeySafetyStore.record(safety, show: show, owner: owner)
        return safety
    }

    /// Whether a read-back is possible at all: an HTTPS Desktop Vault that
    /// isn't this device. The M2 line steers to export when it isn't.
    static var canReadBack: Bool { !otherVaults().isEmpty }

    /// The owner's desktop Vaults on other devices reachable over HTTPS, as
    /// `wss://` bases. Mesh-only Vaults aren't reachable from here yet, so
    /// they don't count toward `Safety` (export instead). This device is
    /// left out by its stored mesh npub and by its own relay host, so a Mac
    /// whose domain is listed can't read back from itself (Tron M2 #3091).
    static func otherVaults() -> [(name: String, base: String)] {
        let config = ConfigService.shared.config
        let ownNpub = HavenConfig.storedOwnMeshNpub.flatMap(HomeVaultLogic.meshNpub(fromInput:))
        let candidates = config.desktopVaultsInEffect(ownNpub: HavenConfig.storedOwnMeshNpub).map {
            ShowKeyRules.VaultCandidate(name: $0.name, httpsURL: $0.httpsURL,
                                        meshNpub: $0.meshNpub.flatMap(HomeVaultLogic.meshNpub(fromInput:)))
        }
        return ShowKeyRules.readBackVaults(candidates, ownMeshNpub: ownNpub, ownHosts: [config.sanitizedRelayURL])
    }

    /// Earlier backups of this show on this device's Vault and the other
    /// Vaults: decrypted, the owner's, and holding this show's key. Read
    /// only to merge their logs; nothing is deleted.
    private static func earlierPayloads(show: String, owner: String,
                                        vaults: [(name: String, base: String)]) async -> [ShowKeyRules.BackupPayload] {
        var events = await VaultSocket.queryAll(path: privatePath, filter: filter(owner: owner, show: show), timeout: 8) ?? []
        for vault in vaults {
            events += await VaultSocket.query(path: privatePath, filter: filter(owner: owner, show: show),
                                              timeout: 8, base: vault.base) ?? []
        }
        var seen = Set<String>(), out: [ShowKeyRules.BackupPayload] = []
        for e in events where seen.insert(e.id).inserted && e.pubkey.lowercased() == owner {
            guard e.tags.contains(where: { $0.count >= 2 && $0[0] == "d" && $0[1] == ShowKeyRules.backupDTag(show: show) }),
                  let plain = try? await MuteListStore.decryptToSelf(e.content, me: owner, nip04: false),
                  let data = plain.data(using: .utf8),
                  let p = try? JSONDecoder().decode(ShowKeyRules.BackupPayload.self, from: data),
                  let hex = Bech32.decode(p.nsec)?.hexString,
                  ShowSigner.derivedPubkey(secretHex: hex) == show else { continue }
            out.append(p)
        }
        return out
    }

    private static func filter(owner: String, show: String? = nil) -> [String: Any] {
        var f: [String: Any] = ["kinds": [ShowKeyRules.backupKind], "authors": [owner]]
        if let show { f["#d"] = [ShowKeyRules.backupDTag(show: show)] }
        return f
    }

    // MARK: - Restore

    struct Restored: Equatable {
        var show: String
        var title: String
        var verdict: ShowKeyRules.RestoreVerdict
    }

    /// Every show key backup on this device's Vault `/private` and on each
    /// other Vault's (`otherVaults()`): on a new phone this device's
    /// `/private` is empty until pairing fills it, while the Desktop Vault
    /// already has the backup. Per show, copies are tried newest first and
    /// the first that opens and holds its show's key is used, so one
    /// corrupt or stale copy can't hide an older good one (Android #3141).
    /// A key that checks out is saved to the Keychain. `notInList` keys are
    /// saved too (they are real) and reported so the user can add them back
    /// or ignore them. Nothing is ever deleted.
    static func restore(owner: String) async -> [Restored] {
        let owner = owner.lowercased()
        guard ZapPayer.activeAccountHex() == owner else { return [] }
        var events = await VaultSocket.queryAll(path: privatePath, filter: filter(owner: owner), timeout: 8) ?? []
        for vault in otherVaults() {
            events += await VaultSocket.query(path: privatePath, filter: filter(owner: owner),
                                              timeout: 8, base: vault.base) ?? []
        }
        let groups = ShowKeyRules.newestFirstPerDTag(events.filter { dTag($0).hasPrefix(ShowKeyRules.backupPrefix) }) {
            (id: $0.id, d: dTag($0), createdAt: Int64($0.created_at))
        }
        guard !groups.isEmpty, ZapPayer.activeAccountHex() == owner else { return [] }
        var claims = PodcastHostClaims()
        claims.ingest(await PodcastDiscovery.fetchHostClaims([owner], readRelays: ConfigService.shared.config.readRelays))
        let listed = claims.shows(host: owner)

        var out: [Restored] = []
        for copies in groups {
            guard var e = copies.first else { continue }
            var payload: ShowKeyRules.BackupPayload?
            for copy in copies where copy.pubkey.lowercased() == owner {
                guard let p = await open(copy, owner: owner),
                      keyPubkey(p) == ShowKeyRules.show(fromDTag: dTag(copy)) else { continue }
                e = copy
                payload = p
                break
            }
            let d = dTag(e)
            let verdict = ShowKeyRules.restoreVerdict(eventAuthor: e.pubkey, owner: owner, dTag: d,
                                                      derivedPubkey: payload.flatMap(keyPubkey), ownerListShows: listed)
            let show = ShowKeyRules.show(fromDTag: d) ?? ""
            if case .refused = verdict {
                print("ShowKeyBackup: a backup was refused")
            } else if let payload {
                // The account may have changed while the Vaults answered.
                guard ZapPayer.activeAccountHex() == owner else { return out }
                if ShowKeyStore.save(nsec: payload.nsec, show: show, owner: owner) == .conflict {
                    print("ShowKeyBackup: a different key is already held for a show; kept it")
                }
                ShowPublishLogStore.markOwned(show, at: payload.created_at)
                var log = ShowPublishLog()
                for id in payload.signed ?? [] { log.add(id) }
                ShowPublishLogStore.merge(log, show: show)
            }
            out.append(Restored(show: show, title: payload?.title ?? "", verdict: verdict))
        }
        return out
    }

    private static func dTag(_ e: NostrEvent) -> String {
        e.tags.first { $0.count >= 2 && $0[0] == "d" }?[1] ?? ""
    }

    /// The decrypted payload, or nil when it doesn't open.
    private static func open(_ e: NostrEvent, owner: String) async -> ShowKeyRules.BackupPayload? {
        guard let plain = try? await MuteListStore.decryptToSelf(e.content, me: owner, nip04: false),
              let data = plain.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ShowKeyRules.BackupPayload.self, from: data)
    }

    /// The pubkey of the payload's nsec, nil when it isn't a key.
    private static func keyPubkey(_ p: ShowKeyRules.BackupPayload) -> String? {
        guard let hex = Bech32.decode(p.nsec)?.hexString else { return nil }
        return ShowSigner.derivedPubkey(secretHex: hex)
    }
}

/// "Export show key" as a NIP-49 ncryptsec (Tron L5: same flow and
/// password rule as `LockedKeyExport`, with copy that says a copy is
/// sharing). A finished export is remembered: it counts toward `Safety`
/// and unlocks `ShowKeyStore.delete(show:afterExport:)`.
@MainActor
enum ShowKeyExport {
    private static func key(_ show: String, _ owner: String) -> String {
        "showKeyExported." + ShowKeyRules.keychainAccount(owner: owner, show: show)
    }

    static func exported(_ show: String, owner: String) -> Bool { UserDefaults.standard.bool(forKey: key(show, owner)) }

    /// The ncryptsec, or the reason it can't be made. Only the active
    /// account's own shows export.
    static func export(show: String, owner: String, password: String, confirm: String) -> Result<String, ExportError> {
        let problem = LockedKeyExport.passwordProblem(password, confirm)
        guard problem.isEmpty else { return .failure(.password(problem)) }
        guard ZapPayer.activeAccountHex() == owner.lowercased(),
              let nsec = ShowKeyStore.nsec(show: show, owner: owner),
              ShowSigner.secretHex(show: show, owner: owner) != nil else { return .failure(.noKey) }
        guard let locked = try? NIP49Service.encrypt(nsec: nsec, password: password) else { return .failure(.failed) }
        return .success(locked)
    }

    /// Called once the user copied or saved the ncryptsec.
    static func markExported(_ show: String, owner: String) {
        UserDefaults.standard.set(true, forKey: key(show, owner))
    }

    enum ExportError: Error, Equatable {
        case password(String)
        case noKey
        case failed
    }
}
