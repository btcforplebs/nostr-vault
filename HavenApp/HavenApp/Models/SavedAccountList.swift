import Foundation

/// The accounts config.json names, read from the file itself, for a clean-up
/// that deletes what belongs to nobody. Every field of `HavenConfig` has a
/// default, so a damaged file can load as "no other accounts": here a missing
/// or odd value gives nil, and the caller deletes nothing.
enum SavedAccountList {
    /// Every account on the device as lowercase hex: the main one, the rest,
    /// and any the vault's own list or a kept key, signer or setting still
    /// names. `hex` decodes an npub. Nil when any of it can't be read.
    static func hexes(folder: URL, vaultFolder: URL, hex: (String) -> String?) -> Set<String>? {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path),
              // A list that was once rebuilt after config.json broke may lack an account.
              !names.contains(where: { $0.hasPrefix("config.json.unreadable-") }),
              let data = try? Data(contentsOf: folder.appendingPathComponent("config.json")),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              config["hasCompletedSetup"] as? Bool == true,
              let owner = config["ownerNpub"] as? String,
              let others = config["whitelistedNpubs"] as? [String] else { return nil }
        var npubs = others + [config["activeAccountNpub"] as? String ?? ""]
        for field in ["accountCredentials", "accountBunkerConfigs", "accountSigningModes"] {
            guard let value = config[field] else { continue }
            guard let entries = value as? [String: Any] else { return nil }
            npubs += entries.keys
        }
        let vaultList = vaultFolder.appendingPathComponent(config["whitelistedNpubsFile"] as? String ?? "whitelisted_npubs.json")
        if files.fileExists(atPath: vaultList.path) {
            guard let data = try? Data(contentsOf: vaultList),
                  let list = try? JSONDecoder().decode([String].self, from: data) else { return nil }
            npubs += list
        }
        guard let ownerHex = hex(owner.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var result: Set<String> = [ownerHex.lowercased()]
        for npub in npubs.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !npub.isEmpty {
            guard let one = hex(npub) else { return nil }
            result.insert(one.lowercased())
        }
        return result
    }
}
