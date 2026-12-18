import Foundation
import Combine
import Security
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Nostr Vault ↔ FIPS Node, the app side: the UDP socket to the v1 bridge
/// (`FipsNodeBridge`) and reaching the signer through it (spec §1.4).
/// Publishes the §1.5 state the signer pill shows. No pairing: like
/// upstream, any local app just asks the node.
@MainActor
final class FipsNodeBridgeClient: ObservableObject {
    static let shared = FipsNodeBridgeClient()

    /// What the pill shows for a FIPS signer.
    @Published private(set) var state: FipsSignerState = .connecting

    static let lastReachedKey = "fipsNode.lastReached"

    nonisolated static var lastReached: Date? {
        get { UserDefaults.standard.object(forKey: lastReachedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastReachedKey) }
    }

    // MARK: - The bridge

    /// One datagram to the bridge and its one reply (1 s).
    nonisolated static func ask(_ out: Data) throws -> Data {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { throw FipsNodeBridge.Failure.noReply }
        defer { close(s) }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = FipsNodeBridge.port.bigEndian
        to.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let sent = out.withUnsafeBytes { b in
            withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, b.baseAddress, out.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        guard sent == out.count else { throw FipsNodeBridge.Failure.noReply }
        var buf = [UInt8](repeating: 0, count: 9216)
        let n = recv(s, &buf, buf.count, 0)
        guard n > 0 else { throw FipsNodeBridge.Failure.noReply }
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

    /// One reach: a v1 `stream` to the signer's node (this node's own npub
    /// hairpins to the door on this phone). Blocking (about 1 s at most):
    /// call it off the main thread. Never touches a relay.
    nonisolated static func reach(signerNode: String, port: UInt16, installed: Bool)
        -> (FipsSignerState, FipsNodeBridge.StreamGrant?) {
        _ = forgotPairing
        let out = FipsSignerStateLogic.reach(ask: ask, signerNode: signerNode, port: port,
                                             installed: installed, lastReached: lastReached)
        if out.0 == .ready { lastReached = Date() }
        return out
    }

    func show(_ s: FipsSignerState) { state = s }

    // MARK: - What the paired build left behind

    /// Builds with bridge v2 pairing kept a per-install app key in the
    /// Keychain and a pinned node in UserDefaults. Nothing uses them now:
    /// removed once per launch, before the first reach.
    nonisolated private static let forgotPairing: Void = {
        UserDefaults.standard.removeObject(forKey: "fipsNode.pinnedNode")
        UserDefaults.standard.removeObject(forKey: "fipsNode.pendingPair")
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "com.havenapp.fipsnode-app-key",
                                kSecAttrAccount as String: "v1"]
        if let group = CredentialStore.privateGroup { q[kSecAttrAccessGroup as String] = group }
        SecItemDelete(q as CFDictionary)
    }()
}
