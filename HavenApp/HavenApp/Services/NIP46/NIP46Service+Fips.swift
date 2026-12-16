import Foundation

extension NIP46Service {
    /// Rewrites a FIPS signer link to the mesh path Go logs in with
    /// (`FipsSignerLink`); a relay link is left alone. `pathChanged` is true
    /// when a live session must not be reused (its loopback port is gone).
    func resolveFipsLink(_ link: inout String) async throws -> (isFips: Bool, pathChanged: Bool) {
        guard BunkerURI.parse(link)?.isFips == true else { return (false, false) }
        let original = link
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                try FipsSignerLink.goLink(for: original)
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
