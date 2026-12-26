import Foundation

extension NIP46Service {
    /// Rewrites a FIPS signer link to the mesh path Go logs in with
    /// (`FipsSignerLink`); a relay link is left alone. `pathChanged` is true
    /// when a live session must not be reused (its loopback port is gone).
    /// A FIPS failure throws and never falls back to a relay.
    func resolveFipsLink(_ link: inout String) async throws -> (isFips: Bool, pathChanged: Bool) {
        // namesFips, not parse: a broken FIPS link must fail here, not go on as a relay link.
        guard BunkerURI.namesFips(link) else { return (false, false) }
        let original = link
        let installed = FipsNodeBridgeClient.fipsNodeInstalled
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                try FipsSignerLink.goLink(for: original, installed: installed)
            }.value
            link = out.link
            RelayProcessManager.shared.addLog("NIP-46: signer reached over FIPS (no relay)", level: "INFO")
            return (true, out.pathChanged)
        } catch {
            connectionState = .error
            RelayProcessManager.shared.addLog("NIP-46: \(error.localizedDescription)", level: "ERROR")
            throw NIP46Error.signerError(error.localizedDescription)
        }
    }
}

extension NIP46Service {
    /// How long after a sign-in that didn't end signed in its signer is
    /// looked at: the screen that asked puts the link from before back first.
    static let unusedFipsPathDelay: UInt64 = 1_000_000_000

    /// A sign-in was cancelled, failed or was refused: the engine started for
    /// it alone stops, unless an account here signs with that signer (it may
    /// only be asleep) or is being added with it. A new try by then counts.
    func releaseFipsPathIfUnused(link: String) {
        guard let info = BunkerURI.parse(link), info.isFips else { return }
        Task {
            try? await Task.sleep(nanoseconds: Self.unusedFipsPathDelay)
            guard !ConfigService.shared.config.signsWithSigner(info.signerPubkey),
                  !AccountAdder.isLoggingIn(to: info.signerPubkey) else { return }
            FipsSignerLink.release(signer: info.signerPubkey)
        }
    }

    /// How long a FIPS sign-in may wait before the screen says the signer is
    /// waking: an awake signer answers in about a second, a locked phone in
    /// about 40 (Go waits 120 for a mesh link, nip46_connect_wait.go).
    static let wakingHintDelay: UInt64 = 4_000_000_000

    /// Starts the "waking your signer" hint for a FIPS link; nil for a relay link.
    func startWakingHint(link: String) -> Task<Void, Never>? {
        guard BunkerURI.parse(link)?.isFips == true else { return nil }
        return Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.wakingHintDelay)
            guard !Task.isCancelled else { return }
            self?.wakingSigner = true
        }
    }

    func endWakingHint(_ hint: Task<Void, Never>?) {
        guard let hint else { return }
        hint.cancel()
        wakingSigner = false
    }
}
