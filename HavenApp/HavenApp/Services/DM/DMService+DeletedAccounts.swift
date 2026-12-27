import Foundation

/// The message files of accounts that are gone from this device.
extension DMService {
    /// Delete Account: deletes the message files of `accounts` (hex) and keeps
    /// anything still running from writing them again. `keeping`: the accounts
    /// that stay.
    func forgetMessages(of accounts: Set<String>, keeping: Set<String>) {
        guard let folder = Self.havenDir else { return }
        let keys = Set(accounts.compactMap(DMAccountFiles.key(account:)))
            .subtracting(keeping.compactMap(DMAccountFiles.key(account:)))
        guard !keys.isEmpty else { return }
        cacheWriter.forget(keys) {
            Self.deleteFiles(in: folder) { names in
                names.filter { name in DMAccountFiles.key(file: name).map(keys.contains) ?? false }
            }
        }
    }

    /// Once per launch: the files left by accounts deleted before Delete
    /// Account took them along. Only when the account list was read from
    /// config.json itself, whole (`SavedAccountList`); otherwise nothing.
    func deleteLeftoverMessages() {
        guard let folder = Self.havenDir else { return }
        let config = ConfigService.shared
        let vaultFolder = config.relayDataDir
        let source = config.accountListSource
        let inMemory = config.allAccountHexes.union([loadedAccountPubkey]).subtracting([""])
        // Starter-pack people are taken off the list at launch when no key is here
        // (`removeStarterPackPicksFromAccounts`), so a signed-out one is not a deleted one.
        let starters = Set(ContactManager.starterNpubsSetupAddedAsAccounts.compactMap { Bech32.decode($0)?.hexString.lowercased() })
        // On the writer's queue: an account added after this writes its files after it.
        cacheWriter.flushThen {
            let offKey = "dmLeftovers.listWasRebuilt"
            if source == .rebuilt {
                // Rebuilt from a backup or .env: it may lack an account, on later launches too.
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                if names.contains(where: { DMAccountFiles.key(file: $0) != nil }) {
                    UserDefaults.standard.set(true, forKey: offKey)
                }
            }
            guard source == .file, !UserDefaults.standard.bool(forKey: offKey),
                  let saved = SavedAccountList.hexes(folder: folder, vaultFolder: vaultFolder,
                                                     hex: { Bech32.decode($0)?.hexString }) else { return }
            Self.deleteFiles(in: folder) { names in
                DMAccountFiles.leftovers(in: names, accounts: saved.union(inMemory).union(starters))
            }
        }
    }

    nonisolated private static func deleteFiles(in folder: URL, _ pick: ([String]) -> [String]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in pick(names) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
