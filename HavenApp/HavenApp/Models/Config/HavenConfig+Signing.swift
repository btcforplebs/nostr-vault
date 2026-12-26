import Foundation

extension HavenConfig {
    // MARK: - Per-Account Signing Mode

    /// Copies the flat nip46* fields into the owner's per-account bunker config.
    /// Setup writes only the flat fields, but activeSigningMode() reads only the
    /// per-account dict — without this the first session after bunker setup
    /// resolves to "local" and every post fails.
    mutating func adoptGlobalBunkerConfigForOwner() {
        guard signingMode == "nip46", !ownerNpub.isEmpty, accountBunkerConfigs[ownerNpub] == nil,
              !nip46BunkerURI.isEmpty || !nip46SignerPubkey.isEmpty else { return }
        accountBunkerConfigs[ownerNpub] = AccountBunkerConfig(
            bunkerURI: nip46BunkerURI,
            signerPubkey: nip46SignerPubkey,
            relayURL: nip46RelayURL,
            secret: nip46Secret,
            clientSecretKey: nip46ClientSecretKey,
            clientPubkey: nip46ClientPubkey
        )
    }

    /// Clears the shared nip46* fields (link, secret and client key) when they
    /// hold `old`'s signer link, so a removed account's link is not left
    /// behind there. Returns whether it cleared them. Whoever becomes active
    /// next copies its own link back in (`syncGlobalNIP46Fields`).
    @discardableResult
    mutating func clearGlobalBunkerLink(ifHolds old: AccountBunkerConfig) -> Bool {
        let holds = (!old.clientPubkey.isEmpty && nip46ClientPubkey == old.clientPubkey)
            || (!old.signerPubkey.isEmpty && nip46SignerPubkey == old.signerPubkey)
            || (!old.bunkerURI.isEmpty && nip46BunkerURI == old.bunkerURI)
        guard holds else { return false }
        clearGlobalBunkerFields()
        return true
    }

    /// Empties every shared nip46* field and goes back to local signing.
    mutating func clearGlobalBunkerFields() {
        signingMode = "local"
        nip46BunkerURI = ""
        nip46SignerPubkey = ""
        nip46RelayURL = ""
        nip46Secret = ""
        nip46ClientSecretKey = ""
        nip46ClientPubkey = ""
    }

    /// Returns the signing mode for the currently active account.
    /// Respects explicit user preference in accountSigningModes if set,
    /// otherwise falls back to auto-detection based on available credentials.
    func activeSigningMode() -> String {
        signingMode(for: activeAccountNpub.isEmpty ? ownerNpub : activeAccountNpub)
    }

    /// Whether owner-forced events (the local relay's NIP-42 AUTH) go to the
    /// owner's remote signer. Read from the owner's own signing mode, explicit
    /// or found from its bunker config, never the active account's: a bunker
    /// set up in the wizard has no `accountSigningModes` entry.
    var ownerSignsWithBunker: Bool {
        !ownerNpub.isEmpty && signingMode(for: ownerNpub) == "nip46"
    }

    /// The key the Go core files a bunker session under: the link's host (the
    /// remote signer), else the stored signer key. For bunkers such as Clave
    /// the host is not the account's own signerPubkey.
    static func signerSessionKey(bunkerURI: String, signerPubkey: String) -> String {
        URLComponents(string: bunkerURI)?.host ?? signerPubkey
    }

    /// Whether an account here signs with this signer now. A link kept beside
    /// a key the account signs with does not count.
    func signsWithSigner(_ host: String) -> Bool {
        func same(_ uri: String, _ pubkey: String) -> Bool {
            Self.signerSessionKey(bunkerURI: uri, signerPubkey: pubkey).lowercased() == host.lowercased()
        }
        // Before setup finishes the link is only in the shared fields.
        if !hasCompletedSetup, signingMode == "nip46", same(nip46BunkerURI, nip46SignerPubkey) { return true }
        return accountBunkerConfigs.contains { npub, link in
            same(link.bunkerURI, link.signerPubkey) && signingMode(for: npub) == "nip46"
        }
    }

    /// The Go session key of the owner's bunker, or nil without one.
    var ownerSessionKey: String? {
        guard let cfg = accountBunkerConfigs[ownerNpub] else { return nil }
        let key = Self.signerSessionKey(bunkerURI: cfg.bunkerURI, signerPubkey: cfg.signerPubkey)
        return key.isEmpty ? nil : key
    }

    /// A pairing secret for the owner's bunker is still pending: the signer
    /// has not accepted this client yet. That login must reach the signer and
    /// may need an approval, so it is never made in the background.
    var ownerPairingPending: Bool {
        guard let cfg = accountBunkerConfigs[ownerNpub] else { return false }
        if !cfg.secret.isEmpty { return true }
        return URLComponents(string: cfg.bunkerURI)?.queryItems?
            .contains { $0.name == "secret" && !($0.value ?? "").isEmpty } ?? false
    }

    /// The owner's bunker link as the Go login takes it, built from the signer
    /// key and relay when no link was stored. No secret: a pending pairing is
    /// never logged in from here (`ownerPairingPending`).
    var ownerBunkerLink: String? {
        guard let cfg = accountBunkerConfigs[ownerNpub] else { return nil }
        if !cfg.bunkerURI.isEmpty { return cfg.bunkerURI }
        guard !cfg.signerPubkey.isEmpty, !cfg.relayURL.isEmpty else { return nil }
        return "bunker://\(cfg.signerPubkey)?relay=\(cfg.relayURL)"
    }

    /// Whether the owner's bunker session has to be opened in the background:
    /// the owner signs with a bunker, but another account is active, so the
    /// active-signer connect at launch never logs the owner in.
    var ownerNeedsBackgroundSession: Bool {
        ownerSignsWithBunker && !activeAccountNpub.isEmpty && activeAccountNpub != ownerNpub
    }

    /// Whether the owner can sign owner-forced events, whichever account is
    /// active. `hasNcryptsecPassword` is asked only for an ncryptsec owner:
    /// without the stored password the key can't be decrypted.
    func ownerCanSign(hasNcryptsecPassword: @autoclosure () -> Bool) -> Bool {
        if ownerSignsWithBunker { return true }
        if !ownerNcryptsec.isEmpty { return hasNcryptsecPassword() }
        return !(ownerHexKey ?? "").isEmpty
    }

    /// The signing mode `activeNpub` would sign with if it were active: the
    /// same rules as activeSigningMode(), for any account.
    func signingMode(for activeNpub: String) -> String {
        // Setup not finished: a signer just picked on the first screen is
        // saved only in the shared nip46 fields. An owner left over from an
        // earlier install has no entry of its own yet, so read the shared
        // fields for it, or the connect is refused before it starts.
        if setupBunkerApplies(to: activeNpub) { return "nip46" }

        // Check explicit user preference first
        if let preferred = accountSigningModes[activeNpub] {
            // Validate the preference is still usable
            if preferred == "nip46" {
                if let cfg = accountBunkerConfigs[activeNpub], !cfg.bunkerURI.isEmpty || !cfg.signerPubkey.isEmpty {
                    return "nip46"
                }
                // Bunker config was removed — fall through to auto-detect
            } else if preferred == "local" {
                return "local"
            }
        }

        // Auto-detect: if a bunker config exists, use nip46
        if let cfg = accountBunkerConfigs[activeNpub], !cfg.bunkerURI.isEmpty || !cfg.signerPubkey.isEmpty {
            return "nip46"
        }

        // Fallback for initial setup: no npub exists yet, check flat config fields
        if activeNpub.isEmpty && signingMode == "nip46" && (!nip46SignerPubkey.isEmpty || !nip46BunkerURI.isEmpty) {
            return "nip46"
        }

        return "local"
    }

    /// Whether `npub` signs with the bunker in the shared nip46 fields because
    /// setup is still running (or no account exists yet).
    private func setupBunkerApplies(to npub: String) -> Bool {
        guard !hasCompletedSetup, npub.isEmpty || npub == ownerNpub else { return false }
        return signingMode == "nip46" && (!nip46SignerPubkey.isEmpty || !nip46BunkerURI.isEmpty)
    }
}
