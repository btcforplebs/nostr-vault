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
        // Off while FIPS Node runs: it has its own nearby links (FipsNodeSwitch).
        core.tick(enabled: !FipsNodePath.isActive)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.core.tick(enabled: self?.enabled == true && !FipsNodePath.isActive) }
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
        var readyAt: Date?
        var dialing = false
        var lastDial: Date?
        var everLinked = false
    }

    private struct InFlow {
        let relay: NearbyRelay
        let host: String
    }

    private let engine: NearbyEngine
    private let q = DispatchQueue(label: "nearby.core")
    private var radio: NearbyRadio?
    private lazy var lan = NearbyLANDialer(engine: engine, queue: q)
    private var ownNpub: String?
    private var enginePort: UInt16?
    private var engineUptime: UInt64?
    private var sightings: [String: NearbySighting] = [:]
    private var outFlows: [String: OutFlow] = [:]
    private var inFlows: [ObjectIdentifier: InFlow] = [:]
    /// Which advertised route to try next per npub, and npubs that did not
    /// link waiting out NearbyAdvert.failedBackoff.
    private var nextRoute: [String: Int] = [:]
    private var backoffUntil: [String: Date] = [:]

    init(engine: NearbyEngine) { self.engine = engine }

    func tick(enabled: Bool) {
        q.async { self.step(enabled: enabled) }
    }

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
        // A smaller uptime means the engine restarted, maybe on another port:
        // rebuild, so no flow keeps sending to the old one.
        let restarted = st.uptime_s.map { up in engineUptime.map { up < $0 } ?? false } ?? false
        engineUptime = st.uptime_s
        if radio == nil || radio?.dead == true || ownNpub != npub || restarted {
            if radio?.dead == true { NSLog("[Nearby] radio failed, rebuilding") }
            teardown()
            guard let port = engine.udpPort() else {
                publish?(.waitingForMesh, [])
                return
            }
            engineUptime = st.uptime_s
            startRadio(npub: npub, enginePort: port)
        }
        let linked = Set(st.peers ?? [])
        let now = Date()
        for peer in linked where outFlows[peer] != nil { outFlows[peer]?.everLinked = true }
        dropStale(linked: linked, now: now)
        backoffUntil = backoffUntil.filter { $0.value > now }
        for s in sightings.values.sorted(by: { $0.npub < $1.npub }) where !s.routes.isEmpty && outFlows[s.npub] == nil
            && backoffUntil[s.npub] == nil
            && NearbyAdvert.shouldDial(own: npub, peer: s.npub) && outFlows.count < NearbyAdvert.maxOutbound {
            openFlow(to: s)
        }
        lan.step(sightings: Array(sightings.values), own: npub, linked: linked, now: now)
        for (peer, flow) in outFlows where flow.ready && !flow.dialing {
            let since = flow.lastDial.map { now.timeIntervalSince($0) } ?? .infinity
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
        lan.reset()
        ownNpub = nil
        enginePort = nil
        engineUptime = nil
        sightings = [:]
        outFlows.values.forEach { $0.relay.close() }
        outFlows = [:]
        inFlows.values.forEach { $0.relay.close() }
        inFlows = [:]
        nextRoute = [:]
        backoffUntil = [:]
    }

    private func sighted(_ list: [NearbySighting]) {
        sightings = Dictionary(list.map { ($0.npub, $0) }, uniquingKeysWith: { a, _ in a })
        for (peer, flow) in outFlows where sightings[peer] == nil {
            flow.relay.close()
            outFlows[peer] = nil
        }
    }

    private func dropStale(linked: Set<String>, now: Date) {
        for (peer, flow) in outFlows where !flow.dialing {
            let idle = flow.relay.idle(now: now) > NearbyAdvert.idleTimeout
            // Never linked in time: a fake advert, or the wrong one of several
            // claiming this npub. Back off and try its next route later.
            let noLink = !flow.everLinked && !linked.contains(peer)
                && flow.readyAt.map { now.timeIntervalSince($0) > NearbyAdvert.linkTimeout } == true
            guard idle || noLink else { continue }
            flow.relay.close()
            outFlows[peer] = nil
            if noLink {
                nextRoute[peer, default: 0] += 1
                backoffUntil[peer] = now.addingTimeInterval(NearbyAdvert.failedBackoff)
            }
        }
        for (key, flow) in inFlows {
            let age = now.timeIntervalSince(flow.relay.created)
            if (!flow.relay.answered && age > NearbyAdvert.unansweredTimeout)
                || flow.relay.idle(now: now) > NearbyAdvert.idleTimeout {
                flow.relay.close()
                inFlows[key] = nil
            }
        }
    }

    private func openFlow(to s: NearbySighting) {
        guard let port = enginePort, !s.routes.isEmpty else { return }
        let route = s.routes[(nextRoute[s.npub] ?? 0) % s.routes.count]
        let c = NWConnection(to: route.endpoint, using: NearbyRadio.parameters(interface: route.interface))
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
                self.outFlows[peer]?.readyAt = Date()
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

    /// The sender's address: AWDL (IPv6 link-local, NearbyAdvert.
    /// inboundAddressMayBeAWDL) or a hotspot/LAN neighbour (NearbyLAN.
    /// inboundMayBeLAN); anything else is refused before a byte reaches the
    /// engine. Nil when refused, else the host, for the per-host cap.
    static func nearbyHost(_ endpoint: NWEndpoint) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case let .ipv6(a):
            let awdl = NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: true, isLinkLocal: a.isLinkLocal, interfaceName: a.interface?.name)
            let lan = NearbyLAN.inboundMayBeLAN(v4: nil, isLinkLocalV6: a.isLinkLocal, interfaceName: a.interface?.name)
            return awdl || lan ? "\(a)" : nil
        case let .ipv4(a):
            return NearbyLAN.inboundMayBeLAN(v4: [UInt8](a.rawValue), isLinkLocalV6: false, interfaceName: a.interface?.name) ? "\(a)" : nil
        default:
            return nil
        }
    }

    /// A flow the other side opened: relay it to the engine, which sees an
    /// inbound handshake and learns who it is from Noise. AWDL or a hotspot/
    /// LAN neighbour (NearbyLAN), its own
    /// cap (never blocks our outbound), two per sender address, and dropped
    /// if the engine has not answered within NearbyAdvert.unansweredTimeout.
    private func accept(_ c: NWConnection) {
        guard let port = enginePort, inFlows.count < NearbyAdvert.maxInbound,
              let host = Self.nearbyHost(c.endpoint),
              inFlows.values.filter({ $0.host == host }).count < NearbyAdvert.maxInboundPerHost
        else { c.cancel(); return }
        let pipe = NearbyConnectionPipe(c)
        guard let relay = NearbyRelay(pipe: pipe, enginePort: port, queue: q) else { c.cancel(); return }
        let key = ObjectIdentifier(relay)
        inFlows[key] = InFlow(relay: relay, host: host)
        c.stateUpdateHandler = { [weak self, weak relay] st in
            guard let self, let relay else { return }
            switch st {
            case .ready:
                let names = c.currentPath?.availableInterfaces.map(\.name) ?? []
                if !NearbyAdvert.pathIsAWDLOnly(interfaceNames: names) && !NearbyLAN.pathIsLANOnly(interfaceNames: names) {
                    NSLog("[Nearby] refused a flow not on AWDL or a LAN only: %@", names.joined(separator: ","))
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
