#if os(macOS) || os(iOS)
import Foundation
import Network

/// Serves one nsite: each request goes through the manifest (path to
/// sha256, `NsiteHostLogic.route`) to a blob file from `blob`. Bound to one
/// address: the FIPS mesh address (the hosted site, blobs from the Vault's
/// Blossom store) or loopback on a free port (the preview, the picked
/// files). One request per connection.
///
/// Anyone on the mesh can reach the hosted site, so it is bounded (Tron):
/// at most `maxConnections` at once (the rest are closed at accept), a
/// request head must arrive within `headTimeout`, and files are streamed in
/// `chunk`-sized pieces from disk, never read whole into memory, and a
/// connection lives `maxLifetime` at most.
final class NsiteServer {
    enum Event { case ready(UInt16), failed(String) }

    static let maxConnections = 32
    static let headTimeout: TimeInterval = 10
    static let chunk = 64 * 1024
    /// Longest a connection lives, request and reply together.
    static let maxLifetime: TimeInterval = 300
    private static let maxHead = 16 * 1024

    /// Only on `queue`, so every request sees one whole version.
    private var manifest: [String: String]
    private let blob: (String) async -> URL?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "nsite.server")
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false

    /// `host` nil binds 127.0.0.1 on a free port (the preview). `blob` gives
    /// a local file whose content hashes to the sha256 asked for.
    init(manifest: [String: String], host: String?, port: UInt16,
         blob: @escaping (String) async -> URL?, onEvent: @escaping (Event) -> Void) throws {
        self.manifest = manifest
        self.blob = blob
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let h: NWEndpoint.Host = host.map { NWEndpoint.Host($0) } ?? .ipv4(.loopback)
        params.requiredLocalEndpoint = .hostPort(host: h, port: host == nil ? .any : (NWEndpoint.Port(rawValue: port) ?? .any))
        listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .cancelled: self?.portFreed()
            case .ready: onEvent(.ready(listener?.port?.rawValue ?? port))
            case .failed(let e): onEvent(.failed("\(e)"))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
    }

    /// Shuts the port and cuts every open connection, also one in the middle
    /// of a file.
    func stop() {
        listener.cancel()
        queue.async {
            self.stopped = true
            for c in self.connections.values { c.forceCancel() }
        }
        // Never keeps the next start waiting for ever.
        queue.asyncAfter(deadline: .now() + 2) { self.portFreed() }
    }

    /// After `stop`: returns once the port is free to bind again.
    func closed() async {
        await withCheckedContinuation { c in
            queue.async { if self.freed { c.resume() } else { self.waiting.append(c) } }
        }
    }

    private var freed = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func portFreed() {
        freed = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// A new version of the site in one step, with the port open all along.
    func swap(manifest next: [String: String]) { queue.async { self.manifest = next } }

    // Everything below runs on `queue`.

    private func accept(_ c: NWConnection) {
        guard !stopped, connections.count < Self.maxConnections else { c.cancel(); return }
        connections[ObjectIdentifier(c)] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.connections[ObjectIdentifier(c)] = nil
                self?.headDone.remove(ObjectIdentifier(c))
                c.stateUpdateHandler = nil
            default: break
            }
        }
        c.start(queue: queue)
        receiveHead(c, soFar: Data())
        queue.asyncAfter(deadline: .now() + Self.headTimeout) { [weak self] in
            // Still no complete request: dropped.
            if self?.headDone.contains(ObjectIdentifier(c)) == false, c.state != .cancelled { c.cancel() }
        }
        // A reader that stalls can't hold a slot for ever.
        queue.asyncAfter(deadline: .now() + Self.maxLifetime) { if c.state != .cancelled { c.cancel() } }
    }

    private var headDone: Set<ObjectIdentifier> = []

    private func receiveHead(_ c: NWConnection, soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            var head = soFar
            if let data { head.append(data) }
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                self.headDone.insert(ObjectIdentifier(c))
                let route = NsiteHostLogic.route(head[..<end.lowerBound], manifest: self.manifest)
                Task { await self.answer(c, route) }
            } else if error != nil || done || head.count > Self.maxHead {
                c.cancel()
            } else {
                self.receiveHead(c, soFar: head)
            }
        }
    }

    private func finish(_ c: NWConnection, _ reply: Data) {
        queue.async {
            c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    private func answer(_ c: NWConnection, _ route: NsiteHostLogic.Route) async {
        switch route {
        case let .plain(status, reason, text, withBody):
            finish(c, NsiteHostLogic.response(status: status, reason: reason, contentType: "text/plain; charset=utf-8",
                                              body: Data(text.utf8), includeBody: withBody))
        case let .blob(sha, status, type, withBody):
            guard let file = await blob(sha), let handle = try? FileHandle(forReadingFrom: file),
                  let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                finish(c, NsiteHostLogic.response(status: 502, reason: "Bad Gateway", contentType: "text/plain; charset=utf-8",
                                                  body: Data("Blob not in the vault\n".utf8), includeBody: withBody))
                return
            }
            let head = NsiteHostLogic.head(status: status, reason: NsiteHostLogic.reason(status),
                                           contentType: type, contentLength: size)
            queue.async { [weak self] in
                c.send(content: head, completion: .contentProcessed { error in
                    guard error == nil, withBody else { try? handle.close(); c.cancel(); return }
                    self?.stream(handle, to: c)
                })
            }
        }
    }

    /// One chunk at a time: the next is read only once the last was sent.
    private func stream(_ handle: FileHandle, to c: NWConnection) {
        let piece = (try? handle.read(upToCount: Self.chunk)) ?? nil
        guard let piece, !piece.isEmpty else {
            try? handle.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true,
                   completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: piece, completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else { try? handle.close(); c.cancel(); return }
            self.queue.async { self.stream(handle, to: c) }
        })
    }
}

/// The sites on the mesh now, on the Mac and the iPhone: one `NsiteServer`
/// per site on the node's mesh address and the site's own port, each with its
/// own `listen` at the node, renewed one by one. The hosts say which sites
/// should be up (`serve`, called every `lookEvery`) and find the node; nothing
/// here signs, publishes or saves.
@MainActor
final class NsiteRunner {
    enum State: Equatable {
        case starting
        case hosting(link: String)
        /// Not up, tried again at the next look.
        case down(String)
    }

    /// How often the hosts call `serve`: a site that is down is tried again.
    static let lookEvery: TimeInterval = 30
    /// A held listen is asked for again after this long. The node keeps one
    /// for 10 minutes on an iPhone and 24 h on a Mac.
    static let renewEvery: TimeInterval = 170
    private static let startWithin: TimeInterval = 10

    private struct Running {
        /// Nil while the port's last server is still closing.
        var server: NsiteServer?
        var paths: [String: String]
        let port: UInt16
        let address: String
        let link: String
        let run: UUID
        let started: Date
        var renewed: Date?
    }

    private(set) var states: [String: State] = [:] { didSet { if states != oldValue { onChange(states) } } }
    private var running: [String: Running] = [:]
    /// The last server stopped on each port: the next one binds after it.
    private var closing: [UInt16: NsiteServer] = [:]
    private var bridge: Task<Void, Never>?

    private let listen: (UInt16) async -> NsiteHostLogic.ListenReply
    private let unlisten: (UInt16) async -> Void
    private let blob: (String) async -> URL?
    private let onChange: ([String: State]) -> Void

    init(listen: @escaping (UInt16) async -> NsiteHostLogic.ListenReply,
         unlisten: @escaping (UInt16) async -> Void,
         blob: @escaping (String) async -> URL?,
         onChange: @escaping ([String: State]) -> Void) {
        self.listen = listen
        self.unlisten = unlisten
        self.blob = blob
        self.onChange = onChange
    }

    /// Makes `sites` the ones that are up: stops the others, starts what is
    /// missing or sits on an address the node no longer has, renews the rest.
    func serve(_ sites: [NsiteSite], node: (npub: String, address: String), now: Date = Date()) {
        let wanted = Set(sites.map(\.key))
        for key in Set(states.keys).union(running.keys) where !wanted.contains(key) { stop(key) }
        for site in sites {
            guard let r = running[site.key], r.address == node.address else { start(site, node: node, now: now); continue }
            if let renewed = r.renewed {
                if now.timeIntervalSince(renewed) >= Self.renewEvery { askListen(site.key, port: site.port, run: r.run) }
            } else if now.timeIntervalSince(r.started) >= Self.startWithin {
                start(site, node: node, now: now)
            }
        }
    }

    /// The new version, if the site is up.
    func swap(_ key: String, paths: [String: String]) {
        running[key]?.paths = paths
        running[key]?.server?.swap(manifest: paths)
    }

    func stop(_ key: String) {
        states[key] = nil
        guard let r = running.removeValue(forKey: key) else { return }
        shut(r)
        close(r.port)
    }

    private func shut(_ r: Running) {
        guard let server = r.server else { return }
        server.stop()
        closing[r.port] = server
    }

    /// Everything down, with the reason to show on each site. The node is
    /// told too unless it is the one that went away.
    func stopAll(_ keys: [String], why: String, nodeGone: Bool) {
        for (_, r) in running {
            shut(r)
            if !nodeGone { close(r.port) }
        }
        running = [:]
        states = Dictionary(keys.map { ($0, .down(why)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Returns once every request to the node so far was answered.
    func settle() async { await bridge?.value }

    /// Tells the node a port is shut.
    func close(_ port: UInt16) {
        let unlisten = unlisten
        inOrder { await unlisten(port) }
    }

    private func start(_ site: NsiteSite, node: (npub: String, address: String), now: Date) {
        let key = site.key
        if let old = running.removeValue(forKey: key) { shut(old) }
        guard let link = NsiteHostLogic.link(nodeNpub: node.npub, port: site.port) else {
            states[key] = .down("FIPS Node didn't give its address."); return
        }
        // A site that is down keeps its reason on screen until it is up.
        if case .down = states[key] {} else { states[key] = .starting }
        let run = UUID()
        running[key] = Running(paths: site.version.paths, port: site.port, address: node.address, link: link, run: run, started: now)
        guard let last = closing[site.port] else { bind(key, run: run); return }
        Task {
            await last.closed()
            if closing[site.port] === last { closing[site.port] = nil }
            bind(key, run: run)
        }
    }

    private func bind(_ key: String, run: UUID) {
        // Stopped or started over while it waited for the port.
        guard let r = running[key], r.run == run else { return }
        do {
            running[key]?.server = try NsiteServer(manifest: r.paths, host: r.address, port: r.port, blob: blob,
                                                   onEvent: { [weak self] event in
                Task { @MainActor in
                    guard let self, self.running[key]?.run == run else { return }
                    switch event {
                    case .ready: self.askListen(key, port: r.port, run: run)
                    case .failed(let why): self.fail(key, "Couldn't serve on the mesh address: \(why)", close: true)
                    }
                }
            })
        } catch { fail(key, "Couldn't serve on the mesh address.", close: false) }
    }

    private func askListen(_ key: String, port: UInt16, run: UUID) {
        let listen = listen
        inOrder { [weak self] in
            // Stopped or started over while this waited its turn.
            guard self?.running[key]?.run == run else { return }
            let reply = await listen(port)
            guard let self, let r = self.running[key], r.run == run else { return }
            switch reply {
            case .ok:
                self.running[key]?.renewed = Date()
                self.states[key] = .hosting(link: r.link)
            case .refused(let why): self.fail(key, "FIPS Node refused port \(port) (\(why)).", close: false)
            case .none: self.fail(key, "FIPS Node didn't answer. Is it running and up to date?", close: false)
            }
        }
    }

    private func fail(_ key: String, _ why: String, close tell: Bool) {
        if let r = running.removeValue(forKey: key) {
            shut(r)
            if tell { close(r.port) }
        }
        states[key] = .down(why)
    }

    /// Requests to the node go one at a time, in the order they were made: an
    /// `unlisten` from a stop can't land after the `listen` of the next start.
    private func inOrder(_ request: @escaping @MainActor () async -> Void) {
        let before = bridge
        bridge = Task { @MainActor in
            await before?.value
            await request()
        }
    }
}
#endif
