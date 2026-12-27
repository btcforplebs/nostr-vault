import Foundation

/// The message files of accounts that are gone from this device.
extension DMService {
    /// Delete Account: deletes the message files of `accounts` (hex) and keeps
    /// anything still running from writing them again. `keeping`: the accounts
    /// that stay. `then`: on main, when they are gone.
    func forgetMessages(of accounts: Set<String>, keeping: Set<String>, then done: @escaping () -> Void = {}) {
        guard let folder = Self.havenDir else { return done() }
        let keys = Set(accounts.compactMap(DMAccountFiles.key(account:)))
            .subtracting(keeping.compactMap(DMAccountFiles.key(account:)))
        // A shared first half of the key: the files stay, as another account's.
        guard !keys.isEmpty else { return done() }
        cacheWriter.forget(keys) {
            DMAccountFiles.delete(in: folder) { names in
                names.filter { name in DMAccountFiles.key(file: name).map(keys.contains) ?? false }
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Once per launch: the files left by accounts deleted before Delete
    /// Account took them along. Only when the account list was read from
    /// config.json itself, whole, before this launch's first save; otherwise nothing.
    func deleteLeftoverMessages() {
        guard let folder = Self.havenDir else { return }
        let config = ConfigService.shared
        let saved = config.removals.accountsAtLaunch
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
            guard let saved, !UserDefaults.standard.bool(forKey: offKey) else { return }
            DMAccountFiles.delete(in: folder) { names in
                DMAccountFiles.leftovers(in: names, accounts: saved.union(inMemory).union(starters))
            }
        }
    }
}
