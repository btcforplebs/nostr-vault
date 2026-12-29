import Foundation

/// Whose a saved message file is: `dm_cache_<key>.json` and its neighbours are
/// named after the first 16 characters of the account's hex pubkey, so Delete
/// Account's search for the whole pubkey (`AccountDataSweep`) never found them.
enum DMAccountFiles {
    private static let stems = ["dm_cache_", "dm_unreadable_v2_", "dm_unreadable_", "dm_refused_"]
    static let keyLength = 16

    /// The part of `hex` its files are named after. Nil unless it is a whole pubkey.
    static func key(account hex: String) -> String? {
        let hex = hex.lowercased()
        guard hex.count == 64, hex.allSatisfy(isHex) else { return nil }
        return String(hex.prefix(keyLength))
    }

    /// The account key in a message file's name, a copy set aside
    /// (`dm_cache_<key>.unreadable-<time>.json`) included. Nil for any other file.
    static func key(file name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        for stem in stems where name.hasPrefix(stem) {
            let rest = name.dropFirst(stem.count)
            let key = rest.prefix(keyLength)
            guard key.count == keyLength, key.allSatisfy(isHex), rest.dropFirst(keyLength).first == "." else { continue }
            return String(key).lowercased()
        }
        return nil
    }

    /// The message files in `names` of accounts no longer on this device.
    /// `accounts`: every account that is (hex), or nil when that is not known
    /// for certain. Nil, an empty list or one bad entry in it: none.
    static func leftovers(in names: [String], accounts: Set<String>?) -> [String] {
        guard let accounts, !accounts.isEmpty else { return [] }
        let kept = accounts.compactMap(key(account:))
        guard kept.count == accounts.count else { return [] }
        return names.filter { name in key(file: name).map { !kept.contains($0) } ?? false }
    }

    /// Deletes every message file of `accounts` (hex) in `folder`.
    static func delete(in folder: URL, of accounts: Set<String>) {
        let keys = Set(accounts.compactMap(key(account:)))
        delete(in: folder) { names in names.filter { name in key(file: name).map(keys.contains) ?? false } }
    }

    static func delete(in folder: URL, _ pick: ([String]) -> [String]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in pick(names) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private static func isHex(_ c: Character) -> Bool { c.isASCII && c.isHexDigit }
}
