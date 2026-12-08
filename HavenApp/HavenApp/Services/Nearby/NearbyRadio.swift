import Foundation
import Network

/// An AWDL (or shared Wi-Fi) UDP flow as a NearbyPipe.
final class NearbyConnectionPipe: NearbyPipe {
    var onReceive: ((Data) -> Void)?
    let connection: NWConnection

    init(_ connection: NWConnection) { self.connection = connection }

    func start(queue: DispatchQueue) {
        if connection.state == .setup { connection.start(queue: queue) }
        receive()
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.onReceive?(data) }
            if error == nil { self.receive() }
        }
    }

    func send(_ datagram: Data) {
        connection.send(content: datagram, completion: .contentProcessed { _ in })
    }

    func close() { connection.cancel() }
}

/// A device seen in the browse results: every endpoint advertising this npub
/// over AWDL (an impostor can copy a real device's npub; the real one is
/// still among them), each with the AWDL interface it was seen on.
struct NearbySighting: Equatable {
    struct Route: Equatable {
        let endpoint: NWEndpoint
        let interface: NWInterface?
    }
    let npub: String
    let routes: [Route]
}

/// The radio half of NearbyLink: one Bonjour advert, one browser, one
/// listener, all UDP with peer-to-peer on (that is what reaches AWDL). Knows
/// nothing about the engine. Callbacks arrive on `queue`.
final class NearbyRadio {
    var onSightings: (([NearbySighting]) -> Void)?
    var onInbound: ((NWConnection) -> Void)?
    var onState: ((String) -> Void)?

    let queue: DispatchQueue
    private let ownNpub: String
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var stopped = false
    /// The listener or browser failed (iOS fails the listener when the app is
    /// suspended). NearbyLink rebuilds the radio on its next tick.
    private(set) var dead = false

    init(ownNpub: String, queue: DispatchQueue) {
        self.ownNpub = ownNpub
        self.queue = queue
    }

    static func parameters(interface: NWInterface? = nil) -> NWParameters {
        let p = NWParameters.udp
        p.includePeerToPeer = true
        // Outbound flows are pinned to the AWDL interface the peer was seen
        // on, so a peer on the same Wi-Fi is never dialed over en0.
        if let interface { p.requiredInterface = interface }
        return p
    }

    private func report(_ what: String, _ st: String, failed: Bool) {
        onState?("\(what) \(st)")
        if failed && !stopped { dead = true }
    }

    func start() {
        do {
            let l = try NWListener(using: Self.parameters())
            var txt = NWTXTRecord()
            for (k, v) in NearbyAdvert.txt(meshNpub: ownNpub) { txt[k] = v }
            l.service = NWListener.Service(
                name: NearbyAdvert.randomServiceName(), type: NearbyAdvert.serviceType,
                domain: NearbyAdvert.domain, txtRecord: txt)
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .failed, .cancelled: self?.report("listener", "\(st)", failed: true)
                default: self?.report("listener", "\(st)", failed: false)
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.onInbound?(c) }
            l.start(queue: queue)
            listener = l
        } catch {
            report("listener", "failed: \(error)", failed: true)
        }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: NearbyAdvert.serviceType, domain: NearbyAdvert.domain),
                          using: Self.parameters())
        b.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: self?.report("browser", "\(st)", failed: true)
            default: self?.report("browser", "\(st)", failed: false)
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.onSightings?(Self.sightings(results, ownNpub: self.ownNpub))
        }
        b.start(queue: queue)
        browser = b
    }

    func stop() {
        stopped = true
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
    }

    /// One sighting per npub, keeping every AWDL endpoint that claims it
    /// (NearbyAdvert.isPeerToPeer), in a stable order.
    static func sightings(_ results: Set<NWBrowser.Result>, ownNpub: String) -> [NearbySighting] {
        var out: [String: [NearbySighting.Route]] = [:]
        for r in results {
            guard NearbyAdvert.isPeerToPeer(interfaceNames: r.interfaces.map(\.name)),
                  case let .bonjour(record) = r.metadata,
                  let npub = NearbyAdvert.peerNpub(txt: record.dictionary, ownNpub: ownNpub) else { continue }
            let awdl = r.interfaces.first { NearbyAdvert.isPeerToPeer(interfaceNames: [$0.name]) }
            out[npub, default: []].append(.init(endpoint: r.endpoint, interface: awdl))
        }
        return out.map { npub, routes in
            NearbySighting(npub: npub, routes: routes.sorted { "\($0.endpoint)" < "\($1.endpoint)" })
        }.sorted { $0.npub < $1.npub }
    }
}
