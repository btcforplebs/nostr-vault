import Foundation

/// The owner key as one run of setup saves it. Any other key already saved is
/// copied, encrypted and with its password, before it is replaced or cleared.
@MainActor
struct SetupKeySaver {
    /// The key this run saved last, so saving it again makes no copy.
    private var written = (npub: "", ncryptsec: "")

    enum Failure: LocalizedError {
        case notRead, notCopied
        var errorDescription: String? {
            switch self {
            case .notRead: return "The key already saved on this device could not be read, so nothing was changed. Try again."
            case .notCopied: return "The key already saved on this device could not be copied, so nothing was changed."
            }
        }
    }

    /// Runs before the new npub is saved: `config` still holds the earlier
    /// one. Throws with the config and the owner password as they were.
    mutating func save(npub: String, nsec: String, password: String, signer: Bool,
                       in config: inout HavenConfig, tools: SetupKeyTools) throws {
        let typed = npub.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKey = !nsec.isEmpty, hasPassword = !password.isEmpty
        let isOurs = !written.ncryptsec.isEmpty && written.ncryptsec == config.ownerNcryptsec
            && config.ownerNsec.isEmpty && written.npub == typed
        let sameNpub = config.ownerNpub.trimmingCharacters(in: .whitespacesAndNewlines) == typed
        // The key is only opened (slow) when this save could touch it, or
        // would leave it beside another account.
        let stored: SetupOwnerKey.Stored
        var ownerPassword: String?
        if isOurs || (sameNpub && !(hasKey && hasPassword && !signer)) {
            stored = .matches
        } else {
            // A keychain that refuses now may answer later: guessing would
            // lose the password, or let this key sign for another account.
            // Read once: the Mac may ask about each read, and a later one
            // refused would look like a password that doesn't fit.
            if !config.ownerNcryptsec.isEmpty {
                let read = tools.password()
                guard read.password != nil || read.status == errSecItemNotFound else { throw Failure.notRead }
                ownerPassword = read.password
            }
            stored = SetupStoredOwnerKey.stored(in: config, for: typed, password: ownerPassword, tools: tools)
        }
        let action = SetupOwnerKey.action(typedKey: hasKey, hasPassword: hasPassword,
                                          signer: signer, npubKnown: !typed.isEmpty, stored: stored)
        if SetupOwnerKey.needsCopy(action, stored: stored, sameNpub: sameNpub) {
            try copyEncrypted(config, password: ownerPassword, tools)
            try copyPlain(config, tools)
        } else if action == .write, !isOurs, !plainKeyIsOwn(config, typed, tools) {
            // Another plain key, saved beside the account's own encrypted one.
            try copyPlain(config, tools)
        }
        switch action {
        case .write:
            let ncryptsec = try tools.encrypt(nsec, password)
            config.ownerNcryptsec = ncryptsec
            config.ownerNsec = ""
            tools.storePassword(password)
            written = (typed, ncryptsec)
        case .clear:
            config.ownerNcryptsec = ""
            config.ownerNsec = ""
            tools.deletePassword()
        case .keep:
            break
        }
    }

    private func plainKeyIsOwn(_ config: HavenConfig, _ npub: String, _ tools: SetupKeyTools) -> Bool {
        var plain = config
        plain.ownerNcryptsec = ""
        let stored = SetupStoredOwnerKey.stored(in: plain, for: npub, password: nil, tools: tools)
        return stored == .none || stored == .matches
    }

    private func copyEncrypted(_ config: HavenConfig, password: String?, _ tools: SetupKeyTools) throws {
        let ncryptsec = config.ownerNcryptsec
        guard !ncryptsec.isEmpty else { return }
        // A password that doesn't open the key is not its password: setup
        // quit between saving the next key's password and the key itself. An
        // earlier copy of this key then has the right one.
        let hex = password.flatMap { tools.open(config, $0) }
        if let password, hex != nil {
            guard tools.keepCopyPassword(password, SetupKeyCopies.passwordAccount(ncryptsec: ncryptsec)) else {
                throw Failure.notCopied
            }
        }
        try add(hex.flatMap { npub(ofKey: $0, tools) } ?? config.ownerNpub, ncryptsec, tools)
    }

    private func copyPlain(_ config: HavenConfig, _ tools: SetupKeyTools) throws {
        let plain = config.ownerNsec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return }
        guard let hex = SetupStoredOwnerKey.hexKey(plain: plain), let npub = npub(ofKey: hex, tools),
              let data = Bech32.hexToData(hex), let nsec = Bech32.encode(hrp: "nsec", data: data) else {
            throw Failure.notCopied
        }
        // Locked with a password the app makes, so it has to be kept.
        let made = tools.newPassword()
        guard let ncryptsec = try? tools.encrypt(nsec, made),
              tools.keepCopyPassword(made, SetupKeyCopies.passwordAccount(ncryptsec: ncryptsec)) else {
            throw Failure.notCopied
        }
        try add(npub, ncryptsec, tools)
    }

    private func add(_ npub: String, _ ncryptsec: String, _ tools: SetupKeyTools) throws {
        do { try tools.addCopy(npub, ncryptsec) } catch { throw Failure.notCopied }
    }

    private func npub(ofKey hex: String, _ tools: SetupKeyTools) -> String? {
        tools.publicKey(hex).flatMap(Bech32.hexToData).flatMap { Bech32.encode(hrp: "npub", data: $0) }
    }
}
