import Foundation
import Network

extension ArchyVaultRoute {
    static let shared = ArchyVaultRoute { link in
        #if os(iOS)
        return (try? FipsNodeBridge.stream(npub: link.nodeNpub, port: link.port, ask: FipsNodeBridgeClient.ask))
            .map(FipsNodeStreamProxy.Way.stream)
        #else
        // `resolve` also answers while the node is stopped.
        guard let own = FipsNodeBridge.ownAddress(ask: FipsNodeBridgeClient.ask),
              let address = FipsNodeBridge.resolve(npub: link.nodeNpub, ask: FipsNodeBridgeClient.ask),
              let ip = IPv6Address(address) else { return nil }
        return .direct(host: .ipv6(ip), port: link.port, onMesh: { ArchyVaultRoute.isOnMesh($0, own: own) })
        #endif
    }

    /// The answer for a peer FipsMeshService or MacFipsMeshService is asked
    /// to reach, nil when it isn't an Archy vault. They ask this first, so an
    /// Archy vault never gets as far as NV's own engine, also once removed.
    @MainActor
    static func ingress(peer: String) async -> MeshSiteIngress? {
        guard let id = ArchyPeer.vaultID(peer) else { return nil }
        guard let link = ConfigService.shared.config.archyLink(vaultID: id) else { return .failed }
        let base = await Task.detached(priority: .userInitiated) { shared.base(for: link) }.value
        // Removed while this dialled: its port, opened just now, closes again.
        guard ConfigService.shared.config.archyLink(vaultID: id) != nil else {
            shared.release(vaultID: id)
            return .failed
        }
        return base.map(MeshSiteIngress.ready) ?? .failed
    }
}
