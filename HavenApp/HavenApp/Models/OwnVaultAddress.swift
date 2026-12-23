import Foundation

/// The address a post for chosen relays is sent to (StrictRelayPost). One of
/// the owner's own vaults gets `PulledInjection`'s mark: it stores the post
/// and doesn't blast it to the write relays. (The vault's catch-up with the
/// import relays can still upload it later: haven-go `runCatchup`.) Every
/// other relay gets its plain address.
///
/// Only for sending. The marked address is never saved or shown.
enum OwnVaultAddress {
    static func sending(to relay: String, config: HavenConfig,
                        ownNpub: String? = HavenConfig.storedOwnMeshNpub) -> String {
        // A blocked relay keeps the spelling the blocklist knows it by.
        guard !RelayBlocklist.isBlocked(relay), isOwn(relay, config: config, ownNpub: ownNpub) else { return relay }
        return PulledInjection.url(relay)?.absoluteString ?? relay
    }

    /// `relay` is this device's vault or one on Desktop Vaults, by web or
    /// mesh address. False for a vault the app can't tell by its address: a
    /// `.local` name or home address that isn't on Desktop Vaults.
    static func isOwn(_ relay: String, config: HavenConfig,
                      ownNpub: String? = HavenConfig.storedOwnMeshNpub) -> Bool {
        guard let parts = URLComponents(string: relay.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty else { return false }
        if PublicRelayPolicy.isLoopback(host) {
            // Another relay app on this device answers on another port.
            return (parts.port ?? (parts.scheme?.lowercased() == "ws" ? 80 : 443)) == config.relayPort
        }
        if let npub = FipsURL.npub(inFipsHost: host) {
            return config.desktopVaultMeshNpubs(ownNpub: ownNpub).contains(npub)
        }
        let vaults = DesktopVaultsLogic.wssURLs(config.desktopVaultsInEffect(ownNpub: ownNpub))
            + (config.isLocal ? [] : [config.nostrURL])
        return vaults.contains { serves(parts, vault: $0) }
    }

    /// The same host and port, at or under the vault's own path if it has one.
    private static func serves(_ relay: URLComponents, vault: String) -> Bool {
        guard let base = URLComponents(string: vault), let place = place(relay), place == self.place(base) else { return false }
        let path = folders(base)
        return folders(relay).prefix(path.count).elementsEqual(path)
    }

    private static func folders(_ parts: URLComponents) -> [Substring] { parts.path.split(separator: "/") }

    /// `host:port`, with a default port and a trailing dot folded away.
    private static func place(_ parts: URLComponents) -> String? {
        guard let host = parts.host.map(PublicRelayPolicy.normalizedHost), !host.isEmpty else { return nil }
        let port = parts.port.flatMap { $0 == 443 || $0 == 80 ? nil : $0 }
        return port.map { "\(host):\($0)" } ?? host
    }
}
