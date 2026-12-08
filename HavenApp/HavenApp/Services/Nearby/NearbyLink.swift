import Foundation
import Network

/// Nearby: reach your other devices, and anyone else's vault door, over Apple
/// peer-to-peer Wi-Fi (AWDL) with no internet. Off by default.
///
/// The engine's own UDP socket cannot reach AWDL (only Network.framework
/// can), so this carries the bytes: NearbyRadio finds devices advertising
/// `_fips._udp` with a mesh npub, each flow gets a loopback relay
/// (NearbyRelay), and the engine is told the peer lives at that loopback
/// address (NvFipsConnect). Noise, own devices and the strangers' door are the
/// engine's, unchanged. Follows the engine: runs only while it runs.
///
/// iPhone: iOS stops the radio soon after the app leaves the screen, so both
/// apps must be open. Mac: runs in the background until the Mac sleeps.
@MainActor
final class NearbyLink: ObservableObject {
    static let shared = NearbyLink()

    struct Peer: Identifiable, Equatable {
        var id: String { npub }
        let npub: String
        /// On a direct link to the engine now (its `peers`).
        var linked: Bool
    }

    enum State: Equatable {
        case off
        /// The switch is on but the mesh engine is not running.
        case waitingForMesh
        case looking
    }

    nonisolated static let enabledKey = "nearby.enabled"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: NearbyLink.enabledKey)
    @Published private(set) var state: State = .off
    @Published private(set) var peers: [Peer] = []

    private let core: NearbyCore
    private var timer: Timer?

    init(engine: NearbyEngine = LiveNearbyEngine()) {
        core = NearbyCore(engine: engine)
        core.publish = { [weak self] state, peers in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.state != state { self.state = state }
                if self.peers != peers { self.peers = peers }
            }
        }
    }

    /// Called once at launch: follows the switch from then on.
    func startIfWanted() {
        if enabled { arm() }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { arm() } else { disarm() }
    }

    private func arm() {
        guard timer == nil else { return }
        core.tick(enabled: true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.core.tick(enabled: self?.enabled == true) }
        }
    }

    private func disarm() {
        timer?.invalidate()
        timer = nil
        core.tick(enabled: false)
    }
}

/// NearbyLink's radio and flows, confined to one serial queue.
final class NearbyCore {
    var publish: ((NearbyLink.State, [NearbyLink.Peer]) -> Void)?

    private struct OutFlow {
        let relay: NearbyRelay
        var ready = false
        var dialing = false
        var lastDial: Date?
    }

    private let engine: NearbyEngine
    private let q = DispatchQueue(label: "nearby.core")
    private var radio: NearbyRadio?
    private var ownNpub: String?
    private var enginePort: UInt16?
    private var sightings: [String: NearbySighting] = [:]
    private var outFlows: [String: OutFlow] = [:]
    private var inFlows: [ObjectIdentifier: NearbyRelay] = [:]

    init(engine: NearbyEngine) { self.engine = engine }

    func tick(enabled: Bool) {
        q.async { self.step(enabled: enabled) }
    }

    private var flowCount: Int { outFlows.count + inFlows.count }

    private func step(enabled: Bool) {
        guard enabled else {
            teardown()
            publish?(.off, [])
            return
        }
        let st = engine.status()
        guard st.running, let npub = st.npub else {
            teardown()
            publish?(.waitingForMesh, [])
            return
        }
        if radio == nil || ownNpub != npub {
            teardown()
            guard let port = engine.udpPort() else {
                publish?(.waitingForMesh, [])
                return
            }
            startRadio(npub: npub, enginePort: port)
        }
        let linked = Set(st.peers ?? [])
        dropIdle()
        for s in sightings.values where outFlows[s.npub] == nil
            && NearbyAdvert.shouldDial(own: npub, peer: s.npub) && flowCount < NearbyAdvert.maxPeers {
            openFlow(to: s)
        }
        for (peer, flow) in outFlows where flow.ready && !flow.dialing {
            let since = flow.lastDial.map { Date().timeIntervalSince($0) } ?? .infinity
            // Unlinked: try again soon; linked: refresh the address each minute.
            if since >= (linked.contains(peer) ? NearbyAdvert.redialEvery : 10) { dial(peer) }
        }
        publish?(.looking, sightings.keys.sorted().map { NearbyLink.Peer(npub: $0, linked: linked.contains($0)) })
    }

    private func startRadio(npub: String, enginePort: UInt16) {
        ownNpub = npub
        self.enginePort = enginePort
        let r = NearbyRadio(ownNpub: npub, queue: q)
        r.onSightings = { [weak self] list in self?.sighted(list) }
        r.onInbound = { [weak self] c in self?.accept(c) }
        r.onState = { s in NSLog("[Nearby] %@", s) }
        r.start()
        radio = r
    }

    private func teardown() {
        radio?.stop()
        radio = nil
        ownNpub = nil
        enginePort = nil
        sightings = [:]
        outFlows.values.forEach { $0.relay.close() }
        outFlows = [:]
        inFlows.values.forEach { $0.close() }
        inFlows = [:]
    }

    private func sighted(_ list: [NearbySighting]) {
        sightings = Dictionary(list.map { ($0.npub, $0) }, uniquingKeysWith: { a, _ in a })
        for (peer, flow) in outFlows where sightings[peer] == nil {
            flow.relay.close()
            outFlows[peer] = nil
        }
    }

    private func dropIdle() {
        for (peer, flow) in outFlows where flow.relay.idle() > NearbyAdvert.idleTimeout && !flow.dialing {
            flow.relay.close()
            outFlows[peer] = nil
        }
        for (key, relay) in inFlows where relay.idle() > NearbyAdvert.idleTimeout {
            relay.close()
            inFlows[key] = nil
        }
    }

    private func openFlow(to s: NearbySighting) {
        guard let port = enginePort else { return }
        let c = NWConnection(to: s.endpoint, using: NearbyRadio.parameters())
        let pipe = NearbyConnectionPipe(c)
        guard let relay = NearbyRelay(pipe: pipe, enginePort: port, queue: q) else { c.cancel(); return }
        outFlows[s.npub] = OutFlow(relay: relay)
        let peer = s.npub
        c.stateUpdateHandler = { [weak self, weak relay] st in
            guard let self, let relay else { return }
            switch st {
            case .ready:
                guard self.outFlows[peer]?.relay === relay else { return }
                self.outFlows[peer]?.ready = true
                self.dial(peer)
            case .failed, .cancelled:
                if self.outFlows[peer]?.relay === relay { self.outFlows[peer] = nil }
                relay.close()
            default: break
            }
        }
        pipe.start(queue: q)
    }

    /// Hand the engine the peer's loopback address, off this queue (it blocks).
    private func dial(_ peer: String) {
        guard var flow = outFlows[peer], !flow.dialing else { return }
        flow.dialing = true
        flow.lastDial = Date()
        outFlows[peer] = flow
        let address = "127.0.0.1:\(flow.relay.port)"
        let engine = self.engine
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let rc = engine.connect(npub: peer, address: address)
            if rc != 0 { NSLog("[Nearby] connect %@ failed: %d", String(peer.prefix(12)), rc) }
            self?.q.async { self?.outFlows[peer]?.dialing = false }
        }
    }

    /// The sender's address names its interface: anything but AWDL is
    /// refused before a byte reaches the engine. An address with no interface
    /// is checked again on ready.
    static func mayBeAWDL(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case let .ipv6(a): return a.interface.map { NearbyAdvert.isPeerToPeer(interfaceNames: [$0.name]) } ?? true
        case let .ipv4(a): return a.interface.map { NearbyAdvert.isPeerToPeer(interfaceNames: [$0.name]) } ?? true
        default: return false
        }
    }

    /// A flow the other side opened: relay it to the engine, which sees an
    /// inbound handshake and learns who it is from Noise. AWDL only.
    private func accept(_ c: NWConnection) {
        guard let port = enginePort, flowCount < NearbyAdvert.maxPeers,
              Self.mayBeAWDL(c.endpoint) else { c.cancel(); return }
        let pipe = NearbyConnectionPipe(c)
        guard let relay = NearbyRelay(pipe: pipe, enginePort: port, queue: q) else { c.cancel(); return }
        let key = ObjectIdentifier(relay)
        inFlows[key] = relay
        c.stateUpdateHandler = { [weak self, weak relay] st in
            guard let self, let relay else { return }
            switch st {
            case .ready:
                let names = c.currentPath?.availableInterfaces.map(\.name) ?? []
                if !NearbyAdvert.isPeerToPeer(interfaceNames: names) {
                    NSLog("[Nearby] refused a flow not on AWDL")
                    self.inFlows[key] = nil
                    relay.close()
                }
            case .failed, .cancelled:
                self.inFlows[key] = nil
                relay.close()
            default: break
            }
        }
        pipe.start(queue: q)
    }
}
