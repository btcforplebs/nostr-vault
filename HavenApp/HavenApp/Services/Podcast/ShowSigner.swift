import Foundation

/// The one place a show key signs (F4 design §2b, Tron L1). Everything a
/// show key signs goes through `sign`, which refuses any kind outside
/// `ShowKeyRules.allowedKinds`, deletions of anything the show didn't sign,
/// and a show key equal to the owner's. Each signature is logged so the
/// theft alarm (`ShowTheftAlarm`) can tell our events from a thief's.
/// Logs name the kind only, never content. Android twin
/// `data/podcast/ShowSigner.kt`.
@MainActor
enum ShowSigner {
    /// A new random show key, saved in the Keychain before it is returned.
    /// Same generator as account creation (the Go core's
    /// `GeneratePrivateKey`: crypto/rand, valid scalar). Never derived from
    /// the owner nsec, so bunker owners can make one and a show can change
    /// hands. Filed under `owner`, which must be the active account. nil
    /// when the key couldn't be made or saved.
    static func create(owner: String) -> String? {
        let owner = owner.lowercased()
        guard !owner.isEmpty, ZapPayer.activeAccountHex() == owner,
              let pair = NewKeyPair.generate(),
              let show = Bech32.decode(pair.npub)?.hexString.lowercased() else { return nil }
        guard ShowKeyStore.save(nsec: pair.nsec, show: show, owner: owner) == .saved else {
            print("ShowSigner: couldn't save a new show key")
            return nil
        }
        ShowPublishLogStore.markOwned(show, at: Int64(Date().timeIntervalSince1970))
        return show
    }

    /// `owner`'s show key as hex, checked against the pubkey it's filed
    /// under. nil when absent, another account's, or mismatched.
    nonisolated static func secretHex(show: String, owner: String) -> String? {
        guard let nsec = ShowKeyStore.nsec(show: show, owner: owner),
              let hex = Bech32.decode(nsec)?.hexString,
              derivedPubkey(secretHex: hex) == show.lowercased() else { return nil }
        return hex
    }

    nonisolated static func derivedPubkey(secretHex hex: String) -> String? {
        guard let pk = withCStrings([hex], { p in GetPublicKeyC(p[0]) }) else { return nil }
        defer { free(pk) }
        return String(cString: pk).lowercased()
    }

    enum SignError: Error, Equatable {
        case noKey
        case accountChanged
        case refused(String)
        case failed
    }

    /// `newerThan`: when the copy this replaces was signed. It is dated after
    /// that one, so relays keep it when this clock is behind.
    static func sign(kind: Int, content: String, tags: [[String]], show: String,
                     owner: String, newerThan base: Int64? = nil) throws -> NostrEvent {
        let show = show.lowercased(), owner = owner.lowercased()
        // The caller's owner is not trusted: only the active account's shows sign.
        guard !owner.isEmpty, ZapPayer.activeAccountHex() == owner else { throw SignError.accountChanged }
        var log = ShowPublishLogStore.log(show)
        if let why = ShowKeyRules.refusal(kind: kind, tags: tags, show: show, owner: owner, signedIds: log.set,
                                          safe: ShowKeySafetyStore.isSafe(show: show, owner: owner)) {
            print("ShowSigner: refused kind \(kind)")
            throw SignError.refused(why)
        }
        // Never a working nsec in a show event either.
        guard !SecretKeyLeak.refuses(kind: kind, content: content, tags: tags, signer: show) else {
            throw SignError.refused("carries a private key")
        }
        guard let sk = secretHex(show: show, owner: owner) else { throw SignError.noKey }
        let dict = EventPublisher.buildUnsignedEvent(pubkey: show, kind: kind, content: content, tags: tags,
                                                     notBefore: base.map { $0 + 1 })
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8),
              let event = EventPublisher.signWithGoBackend(eventJSON: json, secretKey: sk),
              event.pubkey.lowercased() == show else { throw SignError.failed }
        log.add(event.id)
        ShowPublishLogStore.save(log, show: show)
        return event
    }
}

/// This device's `ShowPublishLog` per show, and when this account got each
/// key (the theft alarm ignores older events). `ShowKeyBackup` merges the
/// log with the other devices' through the encrypted backup.
@MainActor
enum ShowPublishLogStore {
    private static let defaults = UserDefaults.standard
    private static func logKey(_ show: String) -> String { "showPublishLog.\(show.lowercased())" }
    private static func ownedKey(_ show: String) -> String { "showOwnedSince.\(show.lowercased())" }

    static func log(_ show: String) -> ShowPublishLog {
        guard let data = defaults.data(forKey: logKey(show)),
              let log = try? JSONDecoder().decode(ShowPublishLog.self, from: data) else { return ShowPublishLog() }
        return log
    }

    static func save(_ log: ShowPublishLog, show: String) {
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: logKey(show)) }
    }

    static func merge(_ other: ShowPublishLog, show: String) {
        var log = log(show)
        log.merge(other)
        save(log, show: show)
    }

    /// First time wins: a restore on a new device keeps the original date.
    static func markOwned(_ show: String, at time: Int64) {
        let key = ownedKey(show)
        let old = defaults.object(forKey: key) as? Int64
        if old == nil || time < old! { defaults.set(time, forKey: key) }
    }

    static func ownedSince(_ show: String) -> Int64? {
        defaults.object(forKey: ownedKey(show)) as? Int64
    }
}

/// Whether `owner`'s show key is known to exist off this device (Tron M2 on
/// #3091): a backup read back from another device's Vault, or a finished
/// export. `ShowSigner.sign` refuses `ShowKeyRules.needsSafeKinds` until
/// then. Lives in UserDefaults, so a factory reset clears it and the next
/// publish waits for a fresh read-back or export: it errs safe.
@MainActor
enum ShowKeySafetyStore {
    private static func readBackKey(_ owner: String, _ show: String) -> String {
        "showKeyReadBack." + ShowKeyRules.keychainAccount(owner: owner, show: show)
    }

    static func isSafe(show: String, owner: String) -> Bool {
        UserDefaults.standard.bool(forKey: readBackKey(owner, show)) || ShowKeyExport.exported(show, owner: owner)
    }

    /// Kept after a backup's read-back; one success is enough, a later
    /// failed read-back doesn't take it away (the copy still exists).
    static func record(_ safety: ShowKeyRules.Safety, show: String, owner: String) {
        if !safety.readBackFrom.isEmpty { UserDefaults.standard.set(true, forKey: readBackKey(owner, show)) }
    }
}
