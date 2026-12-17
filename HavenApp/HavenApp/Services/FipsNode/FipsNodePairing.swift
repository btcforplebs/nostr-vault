import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Nostr Vault ↔ FIPS Node: pairing (fips-apple docs/PAIRING.md Steps 2 and
/// 4), the pinned node, and reaching the signer through bridge v2 (spec §1.3,
/// §1.4). Publishes the §1.5 state the signer pill shows.
@MainActor
final class FipsNodePairing: ObservableObject {
    static let shared = FipsNodePairing()

    /// What the pill shows for a FIPS signer.
    @Published private(set) var state: FipsSignerState = .connecting
    /// "That wasn't FIPS Node. Nothing was paired." once, after a bad link B.
    @Published var pairMessage: String?

    static let pinnedKey = "fipsNode.pinnedNode"
    static let pendingKey = "fipsNode.pendingPair"
    static let lastReachedKey = "fipsNode.lastReached"

    /// The node npub this app talks to; nil until paired.
    nonisolated static var pinned: String? {
        get { UserDefaults.standard.string(forKey: pinnedKey) }
        set { UserDefaults.standard.set(newValue, forKey: pinnedKey) }
    }

    private var pending: FipsNodePairingLogic.Pending? {
        get { UserDefaults.standard.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(FipsNodePairingLogic.Pending.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.pendingKey) }
    }

    nonisolated static var lastReached: Date? {
        get { UserDefaults.standard.object(forKey: lastReachedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastReachedKey) }
    }

    // MARK: - The bridge

    /// A client on UDP 127.0.0.1:4240 with this install's app key.
    nonisolated static func client() -> FipsBridgeV2Client? {
        FipsNodeAppKey.clientKeys().map { FipsBridgeV2Client(keys: $0, ask: ask) }
    }

    /// One datagram to the bridge and its one reply (1 s).
    nonisolated static func ask(_ out: Data) throws -> Data {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { throw FipsBridgeV2Client.Failure.noReply }
        defer { close(s) }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = FipsNodeProbeLogic.bridgePort.bigEndian
        to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let sent = out.withUnsafeBytes { b in
            withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, b.baseAddress, out.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        guard sent == out.count else { throw FipsBridgeV2Client.Failure.noReply }
        var buf = [UInt8](repeating: 0, count: 9216)
        let n = recv(s, &buf, buf.count, 0)
        guard n > 0 else { throw FipsBridgeV2Client.Failure.noReply }
        return Data(buf[0..<n])
    }

    /// Whether FIPS Node is installed (`fipsnode://` opens). Main thread.
    static var fipsNodeInstalled: Bool {
        guard let url = URL(string: "fipsnode://") else { return false }
        #if canImport(UIKit)
        return UIApplication.shared.canOpenURL(url)
        #else
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        #endif
    }

    // MARK: - Reaching the signer

    /// One reach: `hello` + `auth` with the pinned node, then `stream` to the
    /// signer's node. Blocking (up to a few seconds): call it off the main
    /// thread. Never touches a relay.
    nonisolated static func reach(signerNode: String, port: UInt16, installed: Bool)
        -> (FipsSignerState, FipsBridgeV2Client.StreamGrant?) {
        guard let client = client() else { return (.unreachable(lastReached: lastReached), nil) }
        // Link B never came back: an `ok` auth with `expect_node` pins it (Step 4).
        var pinnedNode = pinned
        if pinnedNode == nil, let p = pendingNow(), (try? client.connect(node: p.expectNode)) != nil {
            pinned = p.expectNode
            UserDefaults.standard.removeObject(forKey: pendingKey)
            pinnedNode = p.expectNode
        }
        let out = FipsSignerStateLogic.reach(client, pinned: pinnedNode, signerNode: signerNode, port: port,
                                             installed: installed, lastReached: lastReached)
        if out.0 == .ready { lastReached = Date() }
        return out
    }

    nonisolated private static func pendingNow() -> FipsNodePairingLogic.Pending? {
        guard let d = UserDefaults.standard.data(forKey: pendingKey),
              let p = try? JSONDecoder().decode(FipsNodePairingLogic.Pending.self, from: d), p.live(at: Date()) else { return nil }
        return p
    }

    func show(_ s: FipsSignerState) { state = s }

    // MARK: - Pairing (Step 2)

    /// Opens link A, but only after a v2 `hello` answers: its node becomes
    /// `expect_node`. With no answer the pill says to turn FIPS Node on.
    func startPairing() {
        let installed = Self.fipsNodeInstalled
        Task {
            let result: Result<(String, String), FipsBridgeV2Client.Failure> = await Task.detached(priority: .userInitiated) {
                guard let client = Self.client() else { return .failure(.badReply) }
                do {
                    let h = try client.hello()
                    return .success((h.node, client.keys.npub))
                } catch let f as FipsBridgeV2Client.Failure {
                    return .failure(f)
                } catch {
                    return .failure(.badReply)
                }
            }.value
            switch result {
            case .success(let (node, app)):
                let n = FipsBridgeV2.hex(FipsBridgeV2.randomBytes(16))
                pending = .init(n: n, expectNode: node, created: Date())
                guard let link = FipsNodePairingLogic.pairURL(app: app, n: n) else { return }
                // The app's own pairing code is the only opener of fipsnode:// (H5).
                PlatformURL.open(link)
            case .failure(let f):
                state = FipsSignerStateLogic.state(for: f, installed: installed, lastReached: Self.lastReached)
            }
        }
    }

    /// Link B (`nostrvault://fipsnode?…`). True when the URL was one.
    @discardableResult
    func handleReturn(_ url: URL) -> Bool {
        guard FipsNodePairingLogic.isReturnLink(url) else { return false }
        guard let keys = FipsNodeAppKey.clientKeys() else { return true }
        var p = pending
        let result = FipsNodePairingLogic.handleReturn(url, pending: &p, appX: keys.x, now: Date(),
                                                       verify: FipsNodeAppKey.verify)
        pending = p
        switch result {
        case .pin(let node):
            Self.pinned = node
            state = .connecting
            NotificationCenter.default.post(name: .fipsNodePaired, object: node)
        case .reject:
            pairMessage = FipsNodePairingLogic.rejectMessage
        case .ignore:
            break
        }
        return true
    }

    /// "This isn't your FIPS Node" → the user re-pairs on purpose.
    func forgetPin() {
        Self.pinned = nil
        state = .notPaired
    }
}

extension Notification.Name {
    /// A node was pinned (object: its npub): a waiting FIPS sign-in tries again.
    static let fipsNodePaired = Notification.Name("fipsNodePaired")
}
