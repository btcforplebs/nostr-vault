import Foundation
import Network

/// Dials the LAN-only sightings: resolves the advert to an address and hands
/// it to the engine, again each minute while linked, every 10 s while not.
/// Confined to NearbyCore's queue.
final class NearbyLANDialer {
    private let engine: NearbyEngine
    private let q: DispatchQueue
    private var lastDial: [String: Date] = [:]
    private var busy: [String: NWConnection] = [:]

    init(engine: NearbyEngine, queue: DispatchQueue) {
        self.engine = engine
        self.q = queue
    }

    func step(sightings: [NearbySighting], own: String, linked: Set<String>, now: Date) {
        for s in sightings where s.routes.isEmpty && !s.lanRoutes.isEmpty
            && busy[s.npub] == nil && NearbyAdvert.shouldDial(own: own, peer: s.npub) {
            let since = lastDial[s.npub].map { now.timeIntervalSince($0) } ?? .infinity
            if since >= (linked.contains(s.npub) ? NearbyAdvert.redialEvery : 10) { dial(s, now: now) }
        }
        let seen = Set(sightings.map(\.npub))
        lastDial = lastDial.filter { seen.contains($0.key) }
    }

    func reset() {
        busy.values.forEach { $0.cancel() }
        busy = [:]
        lastDial = [:]
    }

    /// Resolve with a UDP flow that sends nothing, read the peer's address
    /// off its path, close it, then NvFipsConnectLocal off this queue.
    private func dial(_ s: NearbySighting, now: Date) {
        lastDial[s.npub] = now
        let route = s.lanRoutes[0]
        let p = NWParameters.udp
        if let ip = p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        if let i = route.interface { p.requiredInterface = i }
        let c = NWConnection(to: route.endpoint, using: p)
        busy[s.npub] = c
        let peer = s.npub
        let engine = self.engine
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready:
                let addr = NearbyLAN.address(c.currentPath?.remoteEndpoint)
                c.cancel()
                guard let addr else {
                    NSLog("[Nearby] LAN peer %@ has no nearby IPv4", String(peer.prefix(12)))
                    self.busy[peer] = nil
                    return
                }
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let rc = engine.connectLocal(npub: peer, address: addr)
                    if rc != 0 { NSLog("[Nearby] LAN connect %@ failed: %d", String(peer.prefix(12)), rc) }
                    self?.q.async { self?.busy[peer] = nil }
                }
            case .failed, .waiting:
                c.cancel()
                self.busy[peer] = nil
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 5) { [weak self, weak c] in
            guard let self, let c, self.busy[peer] === c, c.state != .ready else { return }
            c.cancel()
            self.busy[peer] = nil
        }
    }
}
