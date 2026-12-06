import Foundation

/// The rules every per-show key follows (NIP-F4: each podcast is its own
/// keypair). Pure, so MediaLogicTests pins them and the Android
/// (`data/podcast/ShowKeyRules.kt`) and web twins can copy the cases.
/// Design: RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §2, Tron's review §7.
enum ShowKeyRules {
    /// Keychain service for raw show nsecs (Apple). Not the NIP-49 password
    /// service: these are keys, not passwords, and they never leave the
    /// device through iCloud (`ThisDeviceOnly`).
    static let keychainService = "com.havenapp.showkeys"

    // MARK: - What a show key may sign (§2b, Tron L1)

    /// Profile, deletion of its own events, episodes, relay list, Blossom
    /// server list, show metadata. Never 24242 (uploads are signed by the
    /// owner), never notes, DMs, reactions, zaps, comments or wallet kinds.
    static let allowedKinds: Set<Int> = [0, 5, 54, 10002, 10063, 10154]
    /// What a show key's kind 5 may name.
    static let deletableKinds: Set<Int> = [54, 10154]

    /// What a show can't publish until its key is safe (Tron M2 on #3091):
    /// profile, episodes, show metadata. Ep 1 must not go out while the key
    /// is on one device only.
    static let needsSafeKinds: Set<Int> = [0, 54, 10154]

    /// Why the show key must not sign this, or nil when it may. `signedIds`
    /// are event ids this show key signed on this account's devices. `safe`:
    /// the key is known to exist off this device (`Safety.canPublish`, kept
    /// by `ShowKeySafetyStore`).
    static func refusal(kind: Int, tags: [[String]], show: String, owner: String,
                        signedIds: Set<String>, safe: Bool) -> String? {
        let show = show.lowercased(), owner = owner.lowercased()
        if show == owner { return "the show key is the owner key" }
        guard allowedKinds.contains(kind) else { return "kind \(kind) is not a show kind" }
        if needsSafeKinds.contains(kind), !safe { return unsafeRefusal }
        guard kind == 5 else { return nil }
        var named = 0
        for t in tags where t.count >= 2 {
            switch t[0] {
            case "e":
                guard signedIds.contains(t[1].lowercased()) else { return "deletion names an event this show didn't sign" }
                named += 1
            case "a":
                let parts = t[1].split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count >= 2, let k = Int(parts[0]), deletableKinds.contains(k),
                      parts[1].lowercased() == show else { return "deletion names an address that isn't this show's" }
                named += 1
            case "k":
                guard let k = Int(t[1]), deletableKinds.contains(k) else { return "deletion names kind \(t[1])" }
            default: continue
            }
        }
        return named == 0 ? "deletion names nothing" : nil
    }

    static let unsafeRefusal = "this show's key is only on this device; keep a copy before the show goes out"

    // MARK: - Keychain account (Tron S3 on #3091)

    /// A show key is filed under its owner: `<owner>:<show>`, both hex. Only
    /// the owner's own shows are listed, signed or backed up, so the next
    /// account on a device (after a factory reset keeps the keys) can't see
    /// or sign as the last account's shows.
    static func keychainAccount(owner: String, show: String) -> String {
        owner.lowercased() + ":" + show.lowercased()
    }

    /// The show pubkey of a Keychain account when it is `owner`'s, else nil.
    static func show(fromAccount account: String, owner: String) -> String? {
        let parts = account.lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, String(parts[0]) == owner.lowercased(), isHexKey(owner.lowercased()),
              isHexKey(String(parts[1])) else { return nil }
        return String(parts[1])
    }

    // MARK: - Backup (§2c, Tron L2/M3)

    /// NIP-78 app data, owner-signed, NIP-44 owner→owner, on the owner's
    /// Vault `/private` relays only.
    static let backupKind = 30078
    static let backupPrefix = "nv-show-key:"

    static func backupDTag(show: String) -> String { backupPrefix + show.lowercased() }

    /// The show pubkey a backup's `d` tag names, or nil when it isn't one.
    static func show(fromDTag d: String) -> String? {
        guard d.hasPrefix(backupPrefix) else { return nil }
        let k = String(d.dropFirst(backupPrefix.count)).lowercased()
        return isHexKey(k) ? k : nil
    }

    /// Backups from every Vault, one list per `d` tag, newest first, each
    /// event once (the same backup comes back from several Vaults). Restore
    /// keeps the first copy that opens, so one corrupt or stale copy can't
    /// hide an older good one. `key`: (id, d, created_at). Android twin
    /// `ShowKeyRules.newestFirstPerDTag`.
    static func newestFirstPerDTag<T>(_ events: [T], key: (T) -> (id: String, d: String, createdAt: Int64)) -> [[T]] {
        var seen = Set<String>(), order: [String] = [], groups: [String: [T]] = [:]
        for e in events {
            let k = key(e)
            guard seen.insert(k.id).inserted else { continue }
            if groups[k.d] == nil { order.append(k.d) }
            groups[k.d, default: []].append(e)
        }
        return order.map { d in groups[d]!.sorted { key($0).createdAt > key($1).createdAt } }
    }

    /// The line under "Restore show keys from my Vaults". Android twin
    /// `PodcastPublishViewModel.restoreKeys`.
    static func restoreSummary(_ verdicts: [RestoreVerdict]) -> String {
        guard !verdicts.isEmpty else { return "No show keys were found in your Vaults." }
        let refused = verdicts.filter { if case .refused = $0 { return true } else { return false } }.count
        let ok = verdicts.count - refused
        let notListed = verdicts.filter { $0 == .notInList }.count
        var line = ok == 1 ? "1 show key is on this device." : "\(ok) show keys are on this device."
        if notListed > 0 {
            line += notListed == 1 ? " 1 isn't on your list of shows; edit the show and save to add it back."
                : " \(notListed) aren't on your list of shows; edit each show and save to add it back."
        }
        if refused > 0 { line += " \(refused) couldn't be used and \(refused == 1 ? "was" : "were") left alone." }
        return line
    }

    /// What the encrypted content holds.
    struct BackupPayload: Codable, Equatable {
        var nsec: String
        var title: String
        var created_at: Int64
        /// Event ids the show key signed on this account's devices (the
        /// theft alarm's log), so every device knows them.
        var signed: [String]?
    }

    /// Export copy (Tron L5): a copy is sharing, not a hand-over.
    static let exportCaption = "This show's key, locked with your password (NIP-49 ncryptsec). Whoever has it and the password can post as the show. Giving a copy to a co-host shares the show: your copy keeps working. Nostr can't take a key back."

    enum RestoreVerdict: Equatable {
        /// Use it.
        case ok
        /// A real backup, but the owner's 10064/10164 doesn't list the show
        /// (a failed list write, or another app wrote the list). Kept, never
        /// deleted; the user picks "add back" or "ignore" (Tron M3).
        case notInList
        /// Not the owner's, or the key isn't the show the `d` tag names.
        /// Reported and not used; still never deleted.
        case refused(String)
    }

    /// `derivedPubkey`: the pubkey of the decrypted nsec (nil: unreadable).
    /// `ownerListShows`: shows in the owner's newest 10064/10164, nil when
    /// the list couldn't be read.
    static func restoreVerdict(eventAuthor: String, owner: String, dTag: String,
                               derivedPubkey: String?, ownerListShows: Set<String>?) -> RestoreVerdict {
        guard eventAuthor.lowercased() == owner.lowercased() else { return .refused("not written by this account") }
        guard let show = show(fromDTag: dTag) else { return .refused("not a show key backup") }
        guard let derived = derivedPubkey?.lowercased() else { return .refused("can't be read") }
        guard derived == show else { return .refused("the key isn't the show it names") }
        guard let list = ownerListShows, list.contains(show) else { return .notInList }
        return .ok
    }

    // MARK: - Before the first publish (Tron M2)

    /// A show goes public only once its key exists somewhere other than
    /// this device: read back from a Vault on another device, or exported
    /// as an ncryptsec. Pairings don't count, only read-backs.
    struct Safety: Equatable {
        /// Names of other-device Vaults the backup was read back from.
        var readBackFrom: [String] = []
        var exported = false
        /// A Desktop Vault this device can reach over HTTPS exists. Without
        /// one (mesh-only, or none) a read-back can't happen yet, so the line
        /// steers to export only.
        var canReadBack = true

        var canPublish: Bool { !readBackFrom.isEmpty || exported }

        var line: String {
            if !readBackFrom.isEmpty {
                let names = readBackFrom.joined(separator: ", ")
                return "This show's key is saved on \(names)" + (exported ? " and in an export." : ".")
            }
            if exported { return "This show's key is only on this device and in your export. Keep the export safe." }
            return canReadBack
                ? "This show's key is only on this device. Before the show goes out, keep a copy: export it, or save it to a Desktop Vault."
                : "This show's key is only on this device. Before the show goes out, export it and keep the export safe."
        }
    }

    // MARK: - Where a read-back may come from (Tron M2 on #3091)

    struct VaultCandidate: Equatable {
        var name: String
        /// `https://host[:port]`, nil for a mesh-only Vault.
        var httpsURL: String?
        /// Normalized mesh npub, nil without one.
        var meshNpub: String?
    }

    /// The Vaults a backup read-back counts from, as `(name, wss base)`:
    /// HTTPS only, and never this device itself, by mesh npub or by host
    /// (`ownHosts`: this device's relay domain(s)). A read-back from this
    /// device is one copy, not two.
    static func readBackVaults(_ vaults: [VaultCandidate], ownMeshNpub: String?,
                               ownHosts: [String]) -> [(name: String, base: String)] {
        let own = Set(ownHosts.compactMap(hostKey))
        let ownNpub = ownMeshNpub?.lowercased()
        return vaults.compactMap { v in
            guard let https = v.httpsURL, https.lowercased().hasPrefix("https://"),
                  let host = hostKey(https) else { return nil }
            if own.contains(host) { return nil }
            if let ownNpub, v.meshNpub?.lowercased() == ownNpub { return nil }
            let name = v.name.isEmpty ? host : v.name
            return (name, "wss://" + https.dropFirst("https://".count))
        }
    }

    /// `host[:port]`, lowercased, without scheme, path or trailing dot.
    static func hostKey(_ url: String) -> String? {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["wss://", "ws://", "https://", "http://"] where s.hasPrefix(scheme) {
            s = String(s.dropFirst(scheme.count))
        }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        while s.hasSuffix(".") { s.removeLast() }
        return s.isEmpty ? nil : s
    }

    static func isHexKey(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
