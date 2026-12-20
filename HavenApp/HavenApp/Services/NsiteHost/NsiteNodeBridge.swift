#if os(iOS)
import Darwin
import Foundation

/// The phone's FIPS Node bridge on 127.0.0.1:4240, for hosting an nsite
/// (fips-apple docs/BRIDGE_CONTRACT.md: `status`, `listen`, `unlisten`).
/// The same datagrams the Mac's NsiteHost sends; on iPhone any app may
/// `listen` on 1024–16383 with no port gate.
enum NsiteNodeBridge {
    /// One datagram and its reply (1 s; no reply means FIPS Node is not running).
    static func ask(_ request: String) async -> Data? {
        await Task.detached { () -> Data? in
            let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard s >= 0 else { return nil }
            defer { close(s) }
            var tv = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = UInt16(4240).bigEndian
            to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let out = Array(request.utf8)
            let sent = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(s, out, out.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard sent == out.count else { return nil }
            var buf = [UInt8](repeating: 0, count: 9216)
            let n = recv(s, &buf, buf.count, 0)
            return n > 0 ? Data(buf[0..<n]) : nil
        }.value
    }

    /// The node's npub and mesh address, nil when FIPS Node isn't running.
    static func status() async -> (npub: String, address: String, run: String?)? {
        NsiteHostLogic.node(fromStatusReply: await ask(NsiteHostLogic.statusRequest))
    }

    static func listen() async -> NsiteHostLogic.ListenReply {
        NsiteHostLogic.listenReply(await ask(NsiteHostLogic.listenRequest("listen")), op: "listen")
    }

    static func unlisten() async {
        _ = await ask(NsiteHostLogic.listenRequest("unlisten"))
    }
}
#endif
