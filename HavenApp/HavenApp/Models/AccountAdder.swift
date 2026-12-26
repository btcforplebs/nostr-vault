import Foundation

/// What `AccountAdder` needs from the app. `ConfigService` is the real one.
@MainActor
protocol AccountAddStore: SignerPairingStore {
    /// Import Key's way of keeping a key: encrypted in the config, its
    /// password in the keychain.
    func setCredential(nsec: String, password: String, forNpub npub: String) throws
    func setBunkerConfig(_ bunkerConfig: AccountBunkerConfig, forNpub npub: String)
    func setSigningMode(_ mode: String, forNpub npub: String)
    func storedPassword(forNpub npub: String) -> String?
    func setStoredPassword(_ password: String?, forNpub npub: String)
}

/// The signer calls `AccountAdder` makes. None of them touches the session
/// the current account signs with.
@MainActor
protocol AccountAddSigner: AnyObject {
    func newClientKey() -> (secret: String, pubkey: String)?
    /// Logs in without making the signer the active one. Returns the hex
    /// pubkey it signs for, or nil when it didn't answer or refused.
    func login(clientSecret: String, link: String) async throws -> String?
    /// Closes the session a login left open.
    func drop(host: String)
}

/// Adds an account to this device from whatever Settings › Add Account was
/// given. The current account stays active with its key and signer as they
/// were, an account that already has a key or signer is never written to, and
/// a failed or cancelled add leaves nothing behind.
@MainActor
struct AccountAdder {
    enum Problem: Error, Equatable, LocalizedError {
        case alreadyHere
        case signerInUse
        case badSignerLink
        case signerDidNotAnswer
        case keyNotSaved

        var errorDescription: String? {
            switch self {
            case .alreadyHere:
                return "That account is already on this device. Nothing was changed. To change its key or signer, open it in Accounts."
            case .signerInUse:
                return "An account on this device already uses that signer. Nothing was changed."
            case .badSignerLink:
                return "That signer link isn't complete. Copy a new one from your signer app."
            case .signerDidNotAnswer:
                return "Couldn't connect to the signer. Check that it's on, copy a new link from it, and try again."
            case .keyNotSaved:
                return "This device couldn't save the key, so the account wasn't added. Try again."
            }
        }
    }

    let store: AccountAddStore
    let signer: AccountAddSigner

    /// Logins still running, by signer. A cancelled one's session is closed
    /// when it ends, unless a newer try at the same signer is still going.
    /// Each is kept as the client key it logs in with.
    private static var loginsRunning: [String: [(secret: String, pubkey: String)]] = [:]

    // MARK: npub

    func addReadOnly(npub: String) throws {
        guard !isListed(npub) else { throw Problem.alreadyHere }
        list(npub)
        store.save()
    }

    // MARK: Private key

    func addKey(npub: String, nsec: String, password: String) throws {
        try checkCanTakeKey(npub)
        // Both are put back if anything fails: a key kept for an account that
        // is no longer in the list must survive too.
        let oldKey = store.config.accountCredentials[npub]
        let oldPassword = store.storedPassword(forNpub: npub)
        do {
            try store.setCredential(nsec: nsec, password: password, forNpub: npub)
            // Without its password in the keychain the saved key can't be opened.
            guard store.storedPassword(forNpub: npub) == password else { throw Problem.keyNotSaved }
        } catch {
            store.config.accountCredentials[npub] = oldKey
            store.setStoredPassword(oldPassword, forNpub: npub)
            store.save()
            throw Problem.keyNotSaved
        }
        list(npub)
        store.save()
    }

    // MARK: Signer

    /// - Parameters:
    ///   - clientKey: the key a sign-in button already paired; nil makes one.
    ///   - isCancelled: asked when the signer answers, before anything is
    ///     saved. Cancelling the task also works, and ends the wait at once.
    func addSigner(link raw: String, clientKey: (secret: String, pubkey: String)? = nil,
                   isCancelled: () -> Bool) async throws {
        guard let link = BunkerURI.normalized(raw), let info = BunkerURI.parse(link) else { throw Problem.badSignerLink }
        let host = info.signerPubkey
        // Sessions are kept per signer: logging in again would answer from,
        // or replace, the session that account signs with.
        guard !isSignerInUse(host) else { throw Problem.signerInUse }
        if isCancelled() { throw CancellationError() }
        // A retry may be answered from the session a cancelled try is still
        // opening, which only that try's key is paired for: use the same key.
        guard let key = clientKey ?? Self.loginsRunning[host]?.last ?? signer.newClientKey() else { throw Problem.signerDidNotAnswer }

        Self.loginsRunning[host, default: []].append(key)
        do {
            let answer = try await UnstoppableWork.value(of: {
                defer {
                    var left = Self.loginsRunning[host] ?? []
                    if let i = left.firstIndex(where: { $0.secret == key.secret }) { left.remove(at: i) }
                    Self.loginsRunning[host] = left.isEmpty ? nil : left
                }
                return try await signer.login(clientSecret: key.secret, link: link)
            }, late: { closeIfUnused(host) })
            if isCancelled() { throw CancellationError() }
            guard let hex = answer, hex.count == 64, let data = Bech32.hexToData(hex),
                  let npub = Bech32.encode(hrp: "npub", data: data) else { throw Problem.signerDidNotAnswer }
            // Again: the wait is long enough for either to have changed.
            guard !isSignerInUse(host) else { throw Problem.signerInUse }
            try checkCanTakeKey(npub)
            // The pairing secret is spent; sending it again would be refused.
            store.setBunkerConfig(AccountBunkerConfig(
                bunkerURI: Self.withoutSecret(link), signerPubkey: host, relayURL: info.relayURL,
                secret: "", clientSecretKey: key.secret, clientPubkey: key.pubkey), forNpub: npub)
            store.setSigningMode("nip46", forNpub: npub)
            list(npub)
            store.save()
        } catch {
            closeIfUnused(host)
            throw error
        }
    }

    /// Closes the session a login left, unless an account here signs with it
    /// or a login to it is still running (which does this when it ends).
    private func closeIfUnused(_ host: String) {
        if Self.loginsRunning[host] == nil, !isSignerInUse(host) { signer.drop(host: host) }
    }

    /// An account is being added with this signer right now.
    static func isLoggingIn(to host: String) -> Bool { loginsRunning[host] != nil }

    // MARK: Rules

    /// New, or here as view-only and not the one in use: only those may be
    /// given a key or a signer.
    private func checkCanTakeKey(_ npub: String) throws {
        let config = store.config
        let current = Self.clean(config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub)
        guard npub != Self.clean(config.ownerNpub), npub != current,
              !(isListed(npub) && (config.hasStoredCredential(npub: npub) || config.hasSigner(npub: npub)))
        else { throw Problem.alreadyHere }
    }

    private func isListed(_ npub: String) -> Bool {
        ([store.config.ownerNpub] + store.config.whitelistedNpubs).contains { Self.clean($0) == npub }
    }

    private func list(_ npub: String) {
        if !isListed(npub) { store.config.whitelistedNpubs.append(npub) }
    }

    private func isSignerInUse(_ host: String) -> Bool {
        let config = store.config
        var used = config.accountBunkerConfigs.values.map {
            HavenConfig.signerSessionKey(bunkerURI: $0.bunkerURI, signerPubkey: $0.signerPubkey)
        }
        // A connect that failed at sign-in leaves its link in the shared
        // fields; they are only in use while the mode says so.
        if config.signingMode == "nip46" {
            used.append(HavenConfig.signerSessionKey(bunkerURI: config.nip46BunkerURI, signerPubkey: config.nip46SignerPubkey))
        }
        return used.contains { $0.lowercased() == host }
    }

    private static func clean(_ npub: String) -> String {
        npub.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func withoutSecret(_ link: String) -> String {
        guard var parts = URLComponents(string: link) else { return link }
        parts.queryItems = parts.queryItems?.filter {
            $0.name.trimmingCharacters(in: .whitespaces).lowercased() != "secret"
        }
        return parts.string ?? link
    }
}
