import Foundation

extension ConfigService: AccountAddStore {
    func storedPassword(forNpub npub: String) -> String? {
        CredentialStore.getPassword(forNpub: npub)
    }

    func setStoredPassword(_ password: String?, forNpub npub: String) {
        if let password {
            CredentialStore.storePassword(password, forNpub: npub)
        } else {
            CredentialStore.deletePassword(forNpub: npub)
        }
    }
}

/// Signs in to a new account's signer beside the current one
/// (`NIP46ConnectBackgroundC`, as the owner's background session does).
@MainActor
final class AccountAddSignerLogin: AccountAddSigner {
    static let shared = AccountAddSignerLogin()

    func newClientKey() -> (secret: String, pubkey: String)? {
        guard let pair = GenerateKeyPairC() else { return nil }
        defer { free(pair) }
        let parts = String(cString: pair).split(separator: ":").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    func login(clientSecret: String, link: String) async throws -> String? {
        // A FIPS signer may be a locked phone waking up: say so while it does.
        let waking = NIP46Service.shared.startWakingHint(link: link)
        defer { NIP46Service.shared.endWakingHint(waking) }
        let installed = FipsNodeBridgeClient.fipsNodeInstalled
        // Blocking in Go until the signer answers: off the main actor.
        return try await Task.detached(priority: .userInitiated) {
            // A FIPS signer link goes over the mesh path, never a relay.
            let goLink = try FipsSignerLink.goLink(for: link, installed: installed).link
            guard let pubkey = withCStrings([clientSecret, goLink], { p in NIP46ConnectBackgroundC(p[0], p[1]) }) else {
                return nil as String?
            }
            defer { free(pubkey) }
            return String(cString: pubkey)
        }.value
    }

    func drop(host: String) { NIP46Service.dropSession(signerKey: host) }
}
