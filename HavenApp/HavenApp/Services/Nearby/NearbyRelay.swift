import Foundation

/// One side of a nearby flow that carries whole datagrams: the AWDL
/// connection in the app, a fake in tests.
protocol NearbyPipe: AnyObject {
    /// Called with each datagram that arrives from the radio.
    var onReceive: ((Data) -> Void)? { get set }
    func send(_ datagram: Data)
    func close()
}

/// Relays one nearby peer's datagrams between the radio and the engine.
///
/// The engine only knows UDP sockets, and its socket cannot reach AWDL, so
/// each nearby peer gets a loopback socket `127.0.0.1:<port>`: the engine is
/// told the peer lives there (NvFipsConnect), what it sends there goes out on
/// the radio, and what the radio brings is sent from it to the engine's own
/// port. Noise inside the datagrams still names the peer. Only loopback is
/// ever bound or sent to.
final class NearbyRelay {
    let port: UInt16
    private(set) var lastActivity = Date()
    private(set) var toEngine = 0
    private(set) var toRadio = 0

    private let fd: Int32
    private let pipe: NearbyPipe
    private let enginePort: UInt16
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var closed = false
    private let lock = NSLock()

    /// Binds a fresh loopback socket and starts relaying. Nil when the socket
    /// cannot be made (no ports left).
    init?(pipe: NearbyPipe, enginePort: UInt16, queue: DispatchQueue = DispatchQueue(label: "nearby.relay")) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var addr = Self.loopback(port: 0)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &got) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard bound == 0, named == 0 else { Darwin.close(fd); return nil }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        self.fd = fd
        self.port = UInt16(bigEndian: got.sin_port)
        self.pipe = pipe
        self.enginePort = enginePort
        self.queue = queue

        pipe.onReceive = { [weak self] d in self?.fromRadio(d) }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.fromEngine() }
        src.setCancelHandler { Darwin.close(fd) }
        source = src
        src.resume()
    }

    deinit { close() }

    /// Seconds since a datagram last went either way.
    func idle(now: Date = Date()) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return now.timeIntervalSince(lastActivity)
    }

    func close() {
        lock.lock()
        let was = closed
        closed = true
        lock.unlock()
        guard !was else { return }
        pipe.onReceive = nil
        pipe.close()
        source?.cancel()
    }

    private var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    private func touch(engine: Bool) {
        lock.lock()
        lastActivity = Date()
        if engine { toEngine += 1 } else { toRadio += 1 }
        lock.unlock()
    }

    /// Radio → engine: sent from our port, so the engine answers here.
    private func fromRadio(_ d: Data) {
        guard !isClosed, !d.isEmpty, d.count <= 65_507 else { return }
        var to = Self.loopback(port: enginePort)
        let sent = d.withUnsafeBytes { buf in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, d.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if sent == d.count { touch(engine: true) }
    }

    /// Engine → radio. Only the engine's own port is relayed: any other
    /// local program that finds this port is ignored.
    private func fromEngine() {
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buf.withUnsafeMutableBytes { b in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, b.count, 0, $0, &len) }
                }
            }
            guard n > 0 else { return }
            guard UInt16(bigEndian: from.sin_port) == enginePort,
                  from.sin_addr.s_addr == UInt32(INADDR_LOOPBACK).bigEndian, !isClosed else { continue }
            pipe.send(Data(buf[0..<n]))
            touch(engine: false)
        }
    }

    static func loopback(port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
        return a
    }
}
