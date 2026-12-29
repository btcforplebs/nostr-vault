import Foundation

extension ConfigService: SignerLinkStore {
    func restoreSigning(link: AccountBunkerConfig?, mode: String?, forNpub npub: String) {
        // The account may have been deleted while its signer was connecting.
        guard allAccountNpubs.contains(npub) else { return }
        if let link { setBunkerConfig(link, forNpub: npub) } else { removeBunkerConfig(forNpub: npub) }
        config.accountSigningModes[npub] = mode
        // Applied as a change of mode, so the account in use signs that way now.
        setSigningMode(config.signingMode(for: npub), forNpub: npub)
        config.accountSigningModes[npub] = mode
        save()
    }
}
