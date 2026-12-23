import Foundation

/// The owner key as one run of setup saves it. Any other key already saved is
/// copied, encrypted, before it is replaced or cleared.
@MainActor
struct SetupKeySaver {
    /// The key this run saved last, so saving it again makes no copy.
    private var written = (npub: "", ncryptsec: "")

    enum Failure: LocalizedError {
        case notCopied
        var errorDescription: String? {
            "The key already saved on this device could not be copied, so nothing was changed."
        }
    }

    /// Runs before the new npub is saved: `service.config` still holds the
    /// earlier one. Throws with the config as it was.
    mutating func save(npub: String, nsec: String, password: String, signer: Bool, in service: ConfigService) throws {
        let typed = npub.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = service.config
        let canWrite = !nsec.isEmpty && !password.isEmpty && !signer
        let isOurs = !written.ncryptsec.isEmpty && written.ncryptsec == saved.ownerNcryptsec
            && saved.ownerNsec.isEmpty && written.npub == typed
        // The key is only opened (slow) when this save could touch it.
        let sameNpub = saved.ownerNpub.trimmingCharacters(in: .whitespacesAndNewlines) == typed
        let stored: SetupOwnerKey.Stored = isOurs || (sameNpub && !canWrite)
            ? .matches : SetupStoredOwnerKey.stored(in: saved, for: typed)
        let action = SetupOwnerKey.action(typedKey: !nsec.isEmpty, hasPassword: !password.isEmpty,
                                          signer: signer, npubKnown: !typed.isEmpty, stored: stored)
        if SetupOwnerKey.needsCopy(action, stored: stored) { try Self.keepCopy(of: saved, in: service) }
        switch action {
        case .write:
            let ncryptsec = try NIP49Service.encrypt(nsec: nsec, password: password)
            service.config.ownerNcryptsec = ncryptsec
            service.config.ownerNsec = ""
            service.storeOwnerPassword(password)
            written = (typed, ncryptsec)
        case .clear:
            SetupStoredOwnerKey.clear(in: &service.config)
        case .keep:
            break
        }
    }

    private static func keepCopy(of config: HavenConfig, in service: ConfigService) throws {
        let password = NIP49Service.getPasswordFromKeychain()
        do {
            if !config.ownerNcryptsec.isEmpty {
                let hex = password.flatMap { try? config.getDecryptedHexKey(password: $0) }
                let npub = hex.flatMap(npub(ofKey:)) ?? config.ownerNpub
                try service.setupKeyCopies.add(npub: npub, ncryptsec: config.ownerNcryptsec)
                // Best effort: theirs to remember, unless the app made it.
                if let password { CredentialStore.store(password, account: SetupKeyCopies.passwordAccount(npub: npub)) }
            }
            let plain = config.ownerNsec.trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty {
                guard let hex = SetupStoredOwnerKey.hexKey(plain: plain), let npub = npub(ofKey: hex),
                      let data = Bech32.hexToData(hex), let nsec = Bech32.encode(hrp: "nsec", data: data) else {
                    throw Failure.notCopied
                }
                // Locked with a password the app makes, so it has to be kept.
                let made = ConfigService.randomPassword()
                let account = SetupKeyCopies.passwordAccount(npub: npub) + "-plain"
                guard CredentialStore.store(made, account: account), CredentialStore.get(account: account) == made else {
                    throw Failure.notCopied
                }
                try service.setupKeyCopies.add(npub: npub, ncryptsec: NIP49Service.encrypt(nsec: nsec, password: made))
            }
        } catch {
            RelayProcessManager.shared.addLog("Setup kept the saved key: it could not be copied first", level: "ERROR")
            throw Failure.notCopied
        }
    }

    private static func npub(ofKey hex: String) -> String? {
        guard let pk = withCStrings([hex], { p in GetPublicKeyC(p[0]) }) else { return nil }
        defer { free(pk) }
        return Bech32.hexToData(String(cString: pk)).flatMap { Bech32.encode(hrp: "npub", data: $0) }
    }
}
