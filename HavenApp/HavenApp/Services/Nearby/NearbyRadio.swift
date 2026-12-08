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

/// A device seen in the browse results.
struct NearbySighting: Equatable {
    let npub: String
    let endpoint: NWEndpoint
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

    init(ownNpub: String, queue: DispatchQueue) {
        self.ownNpub = ownNpub
        self.queue = queue
    }

    static func parameters() -> NWParameters {
        let p = NWParameters.udp
        p.includePeerToPeer = true
        return p
    }

    func start() {
        do {
            let l = try NWListener(using: Self.parameters())
            var txt = NWTXTRecord()
            for (k, v) in NearbyAdvert.txt(meshNpub: ownNpub) { txt[k] = v }
            l.service = NWListener.Service(
                name: NearbyAdvert.randomServiceName(), type: NearbyAdvert.serviceType,
                domain: NearbyAdvert.domain, txtRecord: txt)
            l.stateUpdateHandler = { [weak self] st in self?.onState?("listener \(st)") }
            l.newConnectionHandler = { [weak self] c in self?.onInbound?(c) }
            l.start(queue: queue)
            listener = l
        } catch {
            onState?("listener failed: \(error)")
        }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: NearbyAdvert.serviceType, domain: NearbyAdvert.domain),
                          using: Self.parameters())
        b.stateUpdateHandler = { [weak self] st in self?.onState?("browser \(st)") }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            self.onSightings?(Self.sightings(results, ownNpub: self.ownNpub))
        }
        b.start(queue: queue)
        browser = b
    }

    func stop() {
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
    }

    /// One sighting per npub (a device can show up on several interfaces),
    /// AWDL only (NearbyAdvert.isPeerToPeer).
    static func sightings(_ results: Set<NWBrowser.Result>, ownNpub: String) -> [NearbySighting] {
        var out: [String: NearbySighting] = [:]
        for r in results {
            guard NearbyAdvert.isPeerToPeer(interfaceNames: r.interfaces.map(\.name)),
                  case let .bonjour(record) = r.metadata,
                  let npub = NearbyAdvert.peerNpub(txt: record.dictionary, ownNpub: ownNpub) else { continue }
            if out[npub] == nil { out[npub] = NearbySighting(npub: npub, endpoint: r.endpoint) }
        }
        return out.values.sorted { $0.npub < $1.npub }
    }
}
