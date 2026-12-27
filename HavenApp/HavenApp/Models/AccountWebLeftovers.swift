import Foundation

/// The web of trust files of accounts gone from this device. The vault engine
/// writes `wot_cache_<hex>.json` and `wot_links_<hex>.json` for each account it
/// was started with, so it can write a deleted account's again until it
/// restarts with the shorter list.
enum AccountWebLeftovers {
    /// Whose file it is, as lowercase hex. Nil for any other file, the shared web's too.
    static func account(file name: String) -> String? {
        for prefix in [WotFiles.accountCachePrefix, WotFiles.accountLinksPrefix] where name.hasPrefix(prefix) {
            // `.tmp`: the engine writes there first, then renames.
            for suffix in [".json", ".json.tmp"] where name.hasSuffix(suffix) {
                let hex = name.dropFirst(prefix.count).dropLast(suffix.count).lowercased()
                if hex.count == 64, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return hex }
            }
        }
        return nil
    }

    static func delete(in folder: URL, where gone: (String) -> Bool) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names {
            guard let hex = account(file: name), gone(hex) else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
