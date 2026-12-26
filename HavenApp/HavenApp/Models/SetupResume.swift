import Foundation

/// Setup that was left halfway, looked at once when the app opens. When an
/// account that can sign was already saved, setup counts as done and the app
/// opens on it. Anything else shows the first screen, and nothing is deleted.
///
/// Before this, someone who closed the Mac's last setup screen had their key
/// saved but came back to the first screen, and "Create an account" there
/// replaced that key.
///
/// Pure Foundation so MediaLogicTests can test it.
enum SetupResume {
    enum Way: Equatable {
        /// The saved key is the saved account's own.
        case key
        /// A signer app had connected for the saved account.
        case signer
    }

    /// `HavenConfig.setupMode` while a signer link is saved but the signer
    /// has not answered yet. The step after a real connect replaces it.
    static let signerPending = "signerpending"

    /// The key is proof, so it goes first; the signer's saved fields count
    /// only when no key is saved: an older build could leave another
    /// account's unanswered signer beside one. `storedKey` opens the key
    /// (slow, reads the keychain), so it is asked only when there is one.
    static func way(_ config: HavenConfig, storedKey: () -> SetupOwnerKey.Stored) -> Way? {
        guard !config.hasCompletedSetup, NpubValidation.hexPubkey(fromNpub: config.ownerNpub) != nil else { return nil }
        if !config.ownerNcryptsec.isEmpty || !config.ownerNsec.isEmpty { return storedKey() == .matches ? .key : nil }
        return signerConnected(config) ? .signer : nil
    }

    /// A saved link is not enough. Setup saves the npub and the mode "full"
    /// only after the signer answered, and the connect uses up the link's
    /// one-time secret.
    static func signerConnected(_ config: HavenConfig) -> Bool {
        config.signingMode == "nip46" && config.setupMode == "full"
            && !config.nip46SignerPubkey.isEmpty && !config.nip46BunkerURI.isEmpty && config.nip46Secret.isEmpty
    }

    static func finish(_ config: inout HavenConfig, _ way: Way) {
        switch way {
        case .signer:
            // The link of the last connect, not one an earlier try left here.
            config.accountBunkerConfigs[config.ownerNpub] = nil
            config.adoptGlobalBunkerConfigForOwner()
        case .key:
            // A link that never connected may be saved beside the key. Left in
            // the shared fields, a later launch would take it for this account's.
            config.clearGlobalBunkerFields()
            config.accountSigningModes[config.ownerNpub] = "local"
        }
        config.hasCompletedSetup = true
    }

    /// The vault's address as setup saves it: a public one stays as it is.
    /// Setup no longer asks for one (Settings › Public on the web).
    static func relayAddress(_ config: HavenConfig) -> String {
        config.isLocal ? "127.0.0.1:\(config.relayPort)" : config.relayURL
    }
}
