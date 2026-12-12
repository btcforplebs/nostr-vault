import Foundation
import Combine
import Network
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Watches for the FIPS Node app: absent, installed but idle, or running with
/// its node npub and fd address. Detection only: nothing routes through it yet.
///
/// iOS asks FIPS Node's bridge `status` (UDP 127.0.0.1:4240). The Mac asks
/// the same bridge first (FIPS Node's Mac tunnel is getting one), then falls
/// back to a utun carrying an fd /128 while the Mac app is installed.
///
/// Checked at launch, on coming to the front and on a network path change.
/// Each check asks twice about 5 s apart, and `state` only moves when
/// `FipsNodeSwitchGate` sees two matching answers.
@MainActor
final class FipsNodeProbe: ObservableObject {
    static let shared = FipsNodeProbe()

    @Published private(set) var state: FipsNodeState = .absent

    private var gate = FipsNodeSwitchGate()
    private var checking = false
    private var observers: Set<AnyCancellable> = []
    private let pathMonitor = NWPathMonitor()

    /// Call once at launch.
    func start() {
        guard observers.isEmpty else { return }
        #if canImport(UIKit)
        let foreground = UIApplication.willEnterForegroundNotification
        #else
        let foreground = NSApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.publisher(for: foreground)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.check() }
            .store(in: &observers)
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "FipsNodeProbe.path"))
        check()
    }

    /// One check: two answers about 5 s apart. A check already under way
    /// covers any trigger that arrives during it.
    func check() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            take(await Self.answer())
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            take(await Self.answer())
        }
    }

    private func take(_ answer: FipsNodeState) {
        if gate.offer(answer, at: Date()) {
            state = gate.current
        }
    }

    /// One answer, off the main thread (the bridge read blocks up to 1 s).
    nonisolated static func answer() async -> FipsNodeState {
        await Task.detached(priority: .utility) { () -> FipsNodeState in
            if let reply = bridgeStatus(), let st = FipsNodeProbeLogic.state(fromStatusReply: reply) {
                // The bridge is unauthenticated UDP on loopback: any app could
                // answer "running". Believe it only when its fd address is on
                // one of this device's tunnels, which takes a VPN to fake.
                return FipsNodeProbeLogic.checked(st, interfaces: ipv6Interfaces())
            }
            #if os(macOS)
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: FipsNodeProbeLogic.macBundleID) != nil
            return FipsNodeProbeLogic.macFallback(installed: installed,
                                                  utunAddress: FipsNodeProbeLogic.utunAddress(ipv6Interfaces()))
            #else
            return .absent
            #endif
        }.value
    }

    /// One `status` datagram to the bridge; nil when nothing answers in 1 s.
    nonisolated static func bridgeStatus(timeout: TimeInterval = 1) -> Data? {
        bridgeAsk(FipsNodeProbeLogic.statusRequest, timeout: timeout)
    }

    /// One request datagram to the bridge (`status`, `listen`, `unlisten`);
    /// nil when nothing answers within `timeout`.
    nonisolated static func bridgeAsk(_ request: String, timeout: TimeInterval = 1) -> Data? {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return nil }
        defer { close(s) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = FipsNodeProbeLogic.bridgePort.bigEndian
        to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let out = Array(request.utf8)
        let sent = withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, out, out.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == out.count else { return nil }
        // Replies are at most 8192 bytes; macOS caps loopback datagrams at 9216.
        var buf = [UInt8](repeating: 0, count: 9216)
        let n = recv(s, &buf, buf.count, 0)
        guard n > 0 else { return nil }
        return Data(buf[0..<n])
    }

    /// (interface name, IPv6 address) for every IPv6 address on this device.
    nonisolated static func ipv6Interfaces() -> [(name: String, address: String)] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [(name: String, address: String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET6) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            out.append((String(cString: p.pointee.ifa_name), String(cString: host)))
        }
        return out
    }
}
