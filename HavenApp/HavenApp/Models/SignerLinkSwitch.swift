import Foundation

/// What `SignerLinkSwitch` needs from the app. `ConfigService` is the real one.
@MainActor
protocol SignerLinkStore: SignerPairingStore {
    func setBunkerConfig(_ bunkerConfig: AccountBunkerConfig, forNpub npub: String)
    func setSigningMode(_ mode: String, forNpub npub: String)
    /// Back to how the account signed before: `link` nil takes the signer off,
    /// `mode` nil leaves the choice to what the account has.
    func restoreSigning(link: AccountBunkerConfig?, mode: String?, forNpub npub: String)
}

/// Connect Remote Signer for an account already here. The new link has to be
/// in place while it connects, so the one before it is kept: a try that fails
/// or is cancelled puts it back, once, and what an old try says later changes
/// nothing.
@MainActor
final class SignerLinkSwitch {
    private struct Try {
        let id: Int
        let npub: String
        let link: AccountBunkerConfig?
        let mode: String?
        let store: SignerLinkStore
    }

    private var running: Try?
    private var lastID = 0

    /// Connects `npub` with `link`. `wait` returns once the signer answered;
    /// it is only asked for the account in use. Throws `CancellationError`
    /// when Cancel or a newer try came first.
    func connect(_ link: AccountBunkerConfig, npub: String, store: SignerLinkStore,
                 wait: @MainActor () async throws -> Void) async throws {
        cancel()
        lastID += 1
        let id = lastID
        running = Try(id: id, npub: npub, link: store.config.accountBunkerConfigs[npub],
                      mode: store.config.accountSigningModes[npub], store: store)
        store.setBunkerConfig(link, forNpub: npub)
        store.setSigningMode("nip46", forNpub: npub)
        let active = store.config.activeAccountNpub.isEmpty ? store.config.ownerNpub : store.config.activeAccountNpub
        do {
            if npub == active { try await wait() }
        } catch {
            guard running?.id == id else { throw CancellationError() }
            cancel()
            throw error
        }
        guard running?.id == id else { throw CancellationError() }
        running = nil
    }

    /// Whether a cancelled login's late answer leaves a session to close:
    /// only one that logged in (`lateAnswer`, the account's key) stored any,
    /// and an account still paired with `clientSecretKey` keeps it. Sessions
    /// are kept per signer, so closing after a login that failed would cut
    /// off a newer link to the same signer.
    static func closesSession(lateAnswer: String?, clientSecretKey: String, config: HavenConfig) -> Bool {
        guard let lateAnswer, !lateAnswer.isEmpty else { return false }
        return config.nip46ClientSecretKey != clientSecretKey
            && !config.accountBunkerConfigs.values.contains { $0.clientSecretKey == clientSecretKey }
    }

    /// Ends the try still running and puts back what was there. Nothing to do
    /// once it has finished.
    func cancel() {
        guard let old = running else { return }
        running = nil
        old.store.restoreSigning(link: old.link, mode: old.mode, forNpub: old.npub)
    }
}
