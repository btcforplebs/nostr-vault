import Foundation

extension NIP46Service {
    /// Rewrites a FIPS signer link to the loopback path Go logs in with
    /// (`FipsSignerLink`, through FIPS Node); a relay link is left alone.
    /// `pathChanged` is true when a live session must not be reused (its
    /// loopback port is new). A FIPS failure throws with the §1.5 text and
    /// never falls back to a relay.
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
            RelayProcessManager.shared.addLog("NIP-46: signer reached through FIPS Node (no relay)", level: "INFO")
            return (true, out.pathChanged)
        } catch {
            // Cancelled meanwhile (an account switch, Cancel): the state on
            // screen belongs to what came after.
            try Task.checkCancellation()
            connectionState = .error
            RelayProcessManager.shared.addLog("NIP-46: \(error.localizedDescription)", level: "ERROR")
            throw NIP46Error.signerError(error.localizedDescription)
        }
    }
}
