import Foundation

/// Which local files and settings belong to one account, for Delete Account
/// on that account's page. The app names per-account caches and settings
/// after the account's hex pubkey or its npub (`deleted_notes_<npub>.json`,
/// `<hex>.json`, `followersSeenAt.<hex>`), so a name holding either one is
/// that account's. Pure, so it is unit-tested; `AppDataWipe.forgetAccount`
/// does the deleting.
enum AccountDataSweep {
    /// Folders never walked: the vault database and config.json belong to
    /// the main account and are not named after one account.
    static let skipped: Set<String> = ["haven_database", "config.json"]

    /// True when `name` holds the account's hex pubkey or npub (any case).
    /// A malformed key matches nothing, so a bad input can't sweep broadly.
    static func belongs(_ name: String, hex: String, npub: String) -> Bool {
        let lower = name.lowercased()
        let hex = hex.lowercased()
        let npub = npub.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hex.count == 64, hex.allSatisfy(\.isHexDigit), lower.contains(hex) { return true }
        if npub.hasPrefix("npub1"), npub.count >= 60, lower.contains(npub) { return true }
        return false
    }

    /// Removes every setting whose name holds one of these accounts' pubkeys.
    static func removeSettings(namedAfter hexes: Set<String>, from defaults: UserDefaults) {
        for name in defaults.dictionaryRepresentation().keys where hexes.contains(where: { belongs(name, hex: $0, npub: "") }) {
            defaults.removeObject(forKey: name)
        }
    }

    /// Factory Reset: every setting that holds one of these accounts' pubkeys or
    /// npubs, in its name or anywhere in what it says.
    static func removeSettings(holding hexes: Set<String>, from defaults: UserDefaults) {
        let accounts = hexes.map { (hex: $0, npub: MeshPairing.npub(hex: $0)) }
        for (name, value) in defaults.dictionaryRepresentation()
        where accounts.contains(where: { belongs(name, hex: $0.hex, npub: $0.npub) || holds(value, hex: $0.hex, npub: $0.npub) }) {
            defaults.removeObject(forKey: name)
        }
    }

    /// True when a setting's value holds the account's hex pubkey or npub: in text,
    /// in saved JSON, or in any item or key of a list.
    static func holds(_ value: Any, hex: String, npub: String) -> Bool {
        switch value {
        case let text as String: return belongs(text, hex: hex, npub: npub)
        case let data as Data: return belongs(String(decoding: data, as: UTF8.self), hex: hex, npub: npub)
        case let list as [Any]: return list.contains { holds($0, hex: hex, npub: npub) }
        case let dict as [String: Any]:
            return dict.contains { belongs($0.key, hex: hex, npub: npub) || holds($0.value, hex: hex, npub: npub) }
        default: return false
        }
    }

    /// A shared setting that lists accounts (`copyAccounts.settled` holds
    /// pubkeys) with this account's entries taken out: list items, and
    /// dictionary keys, that hold its hex or npub. Nil when nothing in it is
    /// this account's, so untouched settings are not rewritten.
    static func scrubbed(_ value: Any, hex: String, npub: String) -> Any? {
        if let list = value as? [String] {
            let kept = list.filter { !belongs($0, hex: hex, npub: npub) }
            return kept.count == list.count ? nil : kept
        }
        if let dict = value as? [String: Any] {
            let kept = dict.filter { !belongs($0.key, hex: hex, npub: npub) }
            return kept.count == dict.count ? nil : kept
        }
        return nil
    }
}
