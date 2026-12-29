import Foundation
#if os(iOS)
import WidgetKit
#endif

extension ConfigService {
    /// Removes one account from this device: its key, its signer, every
    /// per-account setting and the cache files named after it, then pushes the
    /// smaller blocked list to the relay (see `removeAccountEntries`).
    /// Only `DeleteAccountView` calls this, once DELETE is typed: it asks nothing.
    func removeAccount(npub raw: String) {
        let npub = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !npub.isEmpty, npub != config.ownerNpub else { return }
        // First: killed anywhere after this, the next launch finishes the job.
        removals.notes.add(npub)
        let secrets = config.ownSecrets(of: npub)
        config.whitelistedNpubs.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines) == npub }
        removeBunkerConfig(forNpub: npub)
        // Switch away only after the bunker config is gone: removeBunkerConfig
        // already detaches the active signer, and its session drop must land
        // before the owner's connect, which can share the same signer session.
        if config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines) == npub {
            switchActiveAccount(to: nil)
            #if os(iOS)
            // The widgets showed this account; drop that and redraw them.
            NVSharedStore.clear()
            NVThumbnailStore.clear()
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
        removeCredential(forNpub: npub)
        config.removeAccountEntries(npub: npub)
        save()
        finishRemoval(npub, secrets: secrets) { hex, done in
            // Named after part of the key, so the sweep of its files does not match them.
            DMService.shared.forgetMessages(of: [hex], keeping: self.allAccountHexes, then: done)
        }
        keepWebFilesGone(npub)
        syncBlacklistToRelay()
        NotificationCenter.default.post(name: NSNotification.Name("BlockedAccountsUpdated"), object: nil)
    }
}
