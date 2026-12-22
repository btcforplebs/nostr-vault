import Foundation
import Network

/// The one way to a vault on an Archy box: a loopback base,
/// `http://127.0.0.1:<port>/<token>`, whose every connection goes through
/// FIPS Node to the box's node and the vault's port. iPhone and iPad ask the
/// node for a `stream`; the Mac's node has none, so there it is the node's fd
/// address through FIPS Node's tunnel. No NV engine, no `.fips` name and no
/// home network: when FIPS Node can't carry it, there is no base.
final class ArchyVaultRoute: @unchecked Sendable {
    typealias Way = (ArchyVaultLink) -> FipsNodeStreamProxy.Way?

    private let way: Way
    private let lock = NSLock()
    private var open: [ArchyVaultLink: FipsNodeStreamProxy] = [:]

    init(way: @escaping Way) { self.way = way }

    /// Nil when FIPS Node is off or doesn't know the way. Blocks for about a
    /// second at most: call it off the main thread. Never log the base: its
    /// path is this device's token.
    func base(for link: ArchyVaultLink) -> URL? {
        guard way(link) != nil else { return nil }
        lock.lock()
        defer { lock.unlock() }
        // iOS takes the port away while the app is suspended.
        if let proxy = open[link] {
            if proxy.answers() { return FipsNodeStreamLogic.vaultBase(port: proxy.port, token: proxy.token) }
            proxy.stop()
            open[link] = nil
        }
        let way = self.way
        let proxy = FipsNodeStreamProxy(vault: { way(link) })
        guard proxy.start() != nil else { return nil }
        open[link] = proxy
        return FipsNodeStreamLogic.vaultBase(port: proxy.port, token: proxy.token)
    }

    /// The vault was removed, or never got added: its port closes.
    func release(vaultID: String) {
        lock.lock()
        let gone = open.filter { $0.key.vaultID == vaultID }
        for link in gone.keys { open[link] = nil }
        lock.unlock()
        gone.values.forEach { $0.stop() }
    }

    // MARK: The Mac's tunnel

    /// Whether a connection left by the tunnel: its own address is a FIPS
    /// address on a `utun`. A home router can hand out fd… addresses too, and
    /// with FIPS Node off the system would try them for the box's.
    static func isOnMesh(local: String?, interfaces: [(name: String, address: String)]) -> Bool {
        guard let local, let own = IPv6Address(local.prefix { $0 != "%" }.description) else { return false }
        return interfaces.contains {
            $0.name.hasPrefix("utun") && FipsNodeRouteLogic.isFipsAddress($0.address)
                && IPv6Address($0.address)?.rawValue == own.rawValue
        }
    }

    static func isOnMesh(_ connection: NWConnection) -> Bool {
        guard let path = connection.currentPath, case let .hostPort(host, _)? = path.localEndpoint,
              case let .ipv6(address) = host else { return false }
        let interfaces = FipsURL.interfaceAddresses()
        guard isOnMesh(local: "\(address)", interfaces: interfaces) else { return false }
        // And the way out is that tunnel, not a home network the address was
        // merely chosen for.
        return path.availableInterfaces.first.map { $0.name.hasPrefix("utun") } ?? false
    }
}
