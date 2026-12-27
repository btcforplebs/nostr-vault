import Foundation

extension HavenConfig {
    /// Drops everything this config keeps for one account, keyed by its npub.
    ///
    /// Removing an account used to clear only its key, signer and signing
    /// mode. Its blocks stayed in `blockedNpubsPerAccount`, and
    /// `allBlockedNpubsAcrossAccounts` merges every entry into the relay's
    /// device-wide blacklist, so the removed account's blocks kept blocking
    /// people for every account with nothing in the app able to undo it.
    ///
    /// The owner is never removed here: its blocks also live in
    /// `blacklistedNpubs` and its key in the owner fields.
    mutating func removeAccountEntries(npub raw: String) {
        let npub = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !npub.isEmpty, npub != ownerNpub else { return }
        whitelistedNpubs.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines) == npub }
        accountCredentials.removeValue(forKey: npub)
        accountBunkerConfigs.removeValue(forKey: npub)
        accountSigningModes.removeValue(forKey: npub)
        publishRelayListPerAccount.removeValue(forKey: npub)
        notificationPrefsPerAccount.removeValue(forKey: npub)
        blockedNpubsPerAccount.removeValue(forKey: npub)
        unpublishedBlocksPerAccount.removeValue(forKey: npub)
        reachPerAccount.removeValue(forKey: npub)
        blockedNpubsLastSyncTimestamp.removeValue(forKey: npub)
        // Keyed by hex, unlike the others.
        relayListsPerAccount.removeValue(forKey: Self.relayAccountKey(npub))
    }

    /// Everything `ConfigService.removeAccount` does to the config, in one
    /// step: for a removal the app did not finish, and for config.json.bak.
    mutating func dropAccount(npub: String) {
        guard !npub.isEmpty, npub != ownerNpub else { return }
        if activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines) == npub { activeAccountNpub = "" }
        let signer = accountBunkerConfigs[npub]
        removeAccountEntries(npub: npub)
        // The shared fields must not keep its link either.
        if let signer { clearGlobalBunkerLink(ifHolds: signer) }
    }

    /// On this device: the main account, or one in the account list.
    func lists(_ npub: String) -> Bool {
        ([ownerNpub] + whitelistedNpubs).contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == npub }
    }

    /// Named anywhere an account's key, signer or place in the list is kept.
    func holdsAccount(_ npub: String) -> Bool {
        lists(npub) || activeAccountNpub == npub || accountCredentials[npub] != nil
            || accountBunkerConfigs[npub] != nil || accountSigningModes[npub] != nil
    }

    /// The account's own secrets in this config. One that another account
    /// here uses too is left out: the copies must keep it.
    func ownSecrets(of npub: String) -> [String] {
        let signer = accountBunkerConfigs[npub]
        let own = [accountCredentials[npub], signer?.clientSecretKey, signer?.secret].compactMap { $0 }.filter { !$0.isEmpty }
        var rest = self
        rest.dropAccount(npub: npub)
        let kept = Set(rest.accountCredentials.values).union(rest.nip46ClientSecrets.values)
            .union(rest.accountBunkerConfigs.values.map(\.secret)).union([rest.ownerNcryptsec, rest.ownerNsec, rest.nip46Secret])
        return own.filter { !kept.contains($0) }
    }
}
