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

    /// Why the show key must not sign this, or nil when it may. `signedIds`
    /// are event ids this show key signed on this account's devices.
    static func refusal(kind: Int, tags: [[String]], show: String, owner: String,
                        signedIds: Set<String>) -> String? {
        let show = show.lowercased(), owner = owner.lowercased()
        if show == owner { return "the show key is the owner key" }
        guard allowedKinds.contains(kind) else { return "kind \(kind) is not a show kind" }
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

        var canPublish: Bool { !readBackFrom.isEmpty || exported }

        var line: String {
            if !readBackFrom.isEmpty {
                let names = readBackFrom.joined(separator: ", ")
                return "This show's key is saved on \(names)" + (exported ? " and in an export." : ".")
            }
            if exported { return "This show's key is only on this device and in your export. Keep the export safe." }
            return "This show's key is only on this device. Before the show goes out, keep a copy: export it, or save it to a Desktop Vault."
        }
    }

    static func isHexKey(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
