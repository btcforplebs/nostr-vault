import Foundation

/// What a launch knows about deleted accounts.
struct AccountRemovals {
    var notes: AccountRemovalNotes
    /// Every account config.json named when the app started, read before the
    /// first save: a save writes a whole file over a damaged one, which then
    /// looks complete. Nil when it was not certain (`SavedAccountList`).
    fileprivate(set) var accountsAtLaunch: Set<String>?
    /// Taken out of the config at launch: npub and its secrets.
    fileprivate var unfinished: [(npub: String, secrets: [String])] = []

    init(notes: AccountRemovalNotes = AccountRemovalNotes()) { self.notes = notes }
}

/// Delete Account, from the moment the config no longer has the account: the
/// key, the copies of config.json and everything named after it. Also run at
/// launch for a removal the app was killed in (`AccountRemovalNotes`).
extension ConfigService {
    private var configFolder: URL { configURL.deletingLastPathComponent() }

    /// In `init`, before the first save.
    func prepareRemovalsAtLaunch() {
        if accountListSource == .file {
            removals.accountsAtLaunch = SavedAccountList.hexes(folder: configFolder, vaultFolder: relayDataDir,
                                                               hex: { Bech32.decode($0)?.hexString })
        }
        removals.notes = AccountRemovalNotes(folder: configFolder)
        // No config that says whose device this is: the note waits.
        guard accountListSource != .unreadable, config.hasCompletedSetup, !config.ownerNpub.isEmpty else { return }
        for npub in removals.notes.npubs {
            // Never the main account.
            guard npub != config.ownerNpub.trimmingCharacters(in: .whitespacesAndNewlines) else {
                removals.notes.remove(npub)
                continue
            }
            removals.unfinished.append((npub, config.ownSecrets(of: npub)))
            config.dropAccount(npub: npub)
        }
    }

    /// In `init`, after the first save. Nothing else runs yet: no messages
    /// are loaded and the vault has not started.
    func finishRemovalsAtLaunch() {
        for (npub, secrets) in removals.unfinished {
            finishRemoval(npub, secrets: secrets) { hex, done in
                DMAccountFiles.delete(in: self.configFolder, of: [hex])
                done()
            }
        }
        removals.unfinished = []
        guard let known = removals.accountsAtLaunch else { return }
        let here = known.union(allAccountHexes)
        AccountWebLeftovers.delete(in: relayDataDir) { !here.contains($0) }
    }

    /// `deleteMessages` gets the account's hex and calls back when they are gone.
    func finishRemoval(_ npub: String, secrets: [String], deleteMessages: @escaping (String, @escaping () -> Void) -> Void) {
        let hex = Bech32.decode(npub)?.hexString
        AccountRemovalFinish(
            isSaved: { self.isSavedWithout(npub) },
            cleanCopies: { self.cleanConfigCopies(of: npub, secrets: secrets) },
            deleteSecrets: {
                // Both, whatever the first one says.
                let password = CredentialStore.deletePassword(forNpub: npub)
                return CredentialStore.delete(account: HavenConfig.nip46ClientSecretAccount(forNpub: npub)) && password
            },
            deleteFiles: {
                guard let hex else { return }
                FeedService.forgetUnsentContactList(hex)
                AppDataWipe.forgetAccount(hex: hex, npub: npub, appSupport: self.configFolder)
                // After the settings: that sweep forgets it was ever asked about.
                DeletedCopyAccounts.forget(hex: hex, folder: self.relayDataDir)
                AccountWebLeftovers.delete(in: self.relayDataDir) { $0 == hex.lowercased() }
            },
            clearNote: {
                guard let hex else { return self.removals.notes.remove(npub) }
                deleteMessages(hex) { self.removals.notes.remove(npub) }
            }
        ).run()
    }

    /// config.json and the vault's own list as they are on disk now.
    private func isSavedWithout(_ npub: String) -> Bool {
        guard let data = try? Data(contentsOf: configURL),
              let saved = try? JSONDecoder().decode(HavenConfig.self, from: data), !saved.holdsAccount(npub) else { return false }
        let list = (try? Data(contentsOf: relayDataDir.appendingPathComponent(saved.whitelistedNpubsFile)))
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        return !(list ?? []).contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == npub }
    }

    /// config.json.bak keeps every other account; a copy that won't decode
    /// loses only this account's secrets.
    private func cleanConfigCopies(of npub: String, secrets: [String]) -> Bool {
        ConfigFileStore(url: configURL).cleanCopies(
            HavenConfig.self, secrets: secrets, replacingWith: HavenConfig.emptyJSONString, needles: HavenConfig.scrubNeedles
        ) { copy in
            let own = copy.ownSecrets(of: npub)
            copy.dropAccount(npub: npub)
            return own
        }
    }

    /// The running vault still has the account until it restarts with the new
    /// list, and may write its web of trust once more.
    func keepWebFilesGone(_ npub: String) {
        guard let hex = Bech32.decode(npub)?.hexString.lowercased() else { return }
        Task { @MainActor in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !self.config.lists(npub) else { return }
                let relay = RelayProcessManager.shared
                let restarted = !(relay.lastConfig?.lists(npub) ?? false)
                AccountWebLeftovers.delete(in: self.relayDataDir) { $0 == hex }
                if restarted { return }
            }
        }
    }

    /// Factory Reset: the message service still holds the chats, and wrote
    /// them back after their files were deleted.
    func forgetMessagesForReset() {
        // The notes keep their place: an account set up after the reset can be deleted too.
        var notes = removals.notes
        notes.removeAll()
        removals = AccountRemovals(notes: notes)
        DMService.shared.forgetMessages(of: allAccountHexes, keeping: [])
    }
}
