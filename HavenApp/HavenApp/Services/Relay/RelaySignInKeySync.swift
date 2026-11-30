import Foundation

/// Hands the Go engine the owner's key for its own NIP-42 sign-in to the
/// owner's relays (haven-go relay_signin.go): the import, catch-up and the
/// copy of each post run on the engine's sockets, and a paid relay in the
/// owner's list refused them unsigned. Only when the owner signs with a key in
/// the app; a bunker owner or a read-only npub hands over nothing, and the
/// engine marks those relays "needs sign-in". Never a mesh or device key: the
/// engine also refuses any key that isn't the owner's. Go keeps it in memory.
/// Twin of Android `RelaySignInKey.kt`.
enum RelaySignInKeySync {
    /// The owner's key source when the owner signs locally, else nil. Reads the
    /// keychain; derives nothing (a locked key is derived in `push`, off main).
    @MainActor
    static func ownerSource() -> SigningKeySource? {
        let config = ConfigService.shared.config
        guard !config.ownerNpub.isEmpty, config.signingMode(for: config.ownerNpub) == "local",
              case .found(let source) = ConfigService.shared.ownerKeySource() else { return nil }
        return source
    }

    /// Re-hands the running engine the owner's key after it changed under it:
    /// Remove Local Key, or the owner's signing mode switched. Without this Go
    /// keeps signing AUTHs with a deleted key until the next StartRelayC, which
    /// on a Mac can be days (Tron #2813). Android restarts the engine instead.
    @MainActor
    static func refresh() {
        let source = ownerSource()
        refreshQueue.async { push(source) }
    }

    /// Serial, so two quick mode flips (local → bunker → local) land in order.
    private static let refreshQueue = DispatchQueue(label: "RelaySignInKeySync.refresh", qos: .utility)

    /// Call off the main thread, right before StartRelayC: a locked key is
    /// derived here. nil hands over "" (needs sign-in).
    nonisolated static func push(_ source: SigningKeySource?) {
        let key = source.flatMap { try? SigningKeyCache.shared.hexKey(for: $0) } ?? ""
        let rc = key.withCString { SetRelaySignInKeyC(UnsafeMutablePointer(mutating: $0)) }
        if rc != 0 {
            Task { @MainActor in
                RelayProcessManager.shared.addLog("Sign-in: the engine did not take the owner key (\(rc))", level: "ERROR")
            }
        }
    }
}
