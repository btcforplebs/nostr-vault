import Foundation

extension NostrService {
    /// A kind 10000 (mute list) by one of this device's accounts: its public
    /// `p` tags become that account's blocks when the list is newer than the
    /// last one synced, with changes not published yet kept on top
    /// (`UnpublishedBlocks`). The rest of the list (private part, words, hashtags,
    /// threads) goes to `MuteListStore`.
    ///
    /// Runs on the main thread only. Relay events arrive on the processing
    /// queue, and reading `ConfigService.config` there (the account list)
    /// raced main replacing the same struct: an account switch, a block, or
    /// this function's own write for an earlier copy of the list from
    /// another relay. A crash in Array or retain/release code, hard to place.
    ///
    /// `signedHere`: this device just signed it and no relay has it yet
    /// (`ownMuteListAccepted` follows when one does).
    func applyOwnMuteList(_ event: NostrEvent, signedHere: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.applyOwnMuteList(event, signedHere: signedHere) }
            return
        }
        let blockedHexKeys = ProfileRepository.parseMuteListPTags(event.tags)
        let allNpubs = ConfigService.shared.allAccountNpubs
        guard let matchingNpub = allNpubs.first(where: { npub in
            Bech32.decode(npub)?.hexString == event.pubkey
        }) else { return }
        MuteListStore.shared.ingest(event)
        let blockedNpubs = ProfileRepository.hexKeysToNpubs(blockedHexKeys)
        let change = ConfigService.shared.config.applyPublishedBlocks(blockedNpubs, signedAt: event.created_at,
                                                                       reachedRelays: !signedHere, for: matchingNpub)
        if change.saved { ConfigService.shared.save() }
        if change.shown {
            #if DEBUG
            print("NostrService: Synced \(blockedNpubs.count) blocks from Kind 10000 for \(matchingNpub.prefix(8))")
            #endif
            NotificationCenter.default.post(name: NSNotification.Name("BlockedAccountsUpdated"), object: nil)
        }
    }

    /// A relay took `event`, a mute list signed here for `account`: its blocks
    /// count as sent. Until then an app that was closed sends them again.
    func ownMuteListAccepted(_ event: NostrEvent, for account: String) {
        let blocked = ProfileRepository.hexKeysToNpubs(ProfileRepository.parseMuteListPTags(event.tags))
        ConfigService.shared.config.blocksAccepted(blocked, for: account)
        ConfigService.shared.save()
    }
}
