import CryptoKit
import Foundation

/// What FIPS Node looks like to the switch. Nothing reports it on this
/// release: the status probe trusted an unauthenticated loopback reply, so it
/// was removed, and `FipsNodeSwitch` stays on the engine until a trusted
/// source exists.
enum FipsNodeState: Equatable {
    case absent
    case installedIdle
    /// The node is up at this device's fd /128.
    case running(npub: String?, address: String)
}

/// Which way this device reaches the mesh: NV's own engine (libnvfips), or
/// the FIPS Node app's tunnel (plan P4, RESEARCH/NV_NEXT_VERSION_WITH_FIPS_NODE
/// §5). Set only by `FipsNodeSwitch`; read from any thread.
enum FipsNodeRoute: Equatable {
    case engine
    /// FIPS Node runs; `address` is this device's fd /128 (its `status`).
    case fipsNode(address: String)
}

/// The route in force now. A lock, not an actor: `FipsHostBlocker` and the
/// media loaders ask from URLSession's threads.
enum FipsNodePath {
    private static let lock = NSLock()
    private static var route: FipsNodeRoute = .engine

    static var current: FipsNodeRoute {
        lock.withLock { route }
    }

    /// True while FIPS Node carries this device's mesh traffic.
    static var isActive: Bool {
        if case .fipsNode = current { return true }
        return false
    }

    static func set(_ next: FipsNodeRoute) {
        lock.withLock { route = next }
    }
}

/// The pure parts of the FIPS Node path, unit-tested in MediaLogicTests.
enum FipsNodeRouteLogic {
    /// The port haven-go's fd listener serves on (haven-go mesh_fd_listener.go)
    /// and the one NV's engine serves on its mesh address (fips-v2-android
    /// MESH_PORT). One port for both, so a base never depends on which path
    /// the other device is on.
    static let meshPort = 80

    /// The fd address FIPS derives for an npub: fd, then the first 15 bytes of
    /// SHA-256(the 32-byte x-only key), as upstream FipsAddress::from_node_addr
    /// and fips-apple docs/BRIDGE_CONTRACT.md. Nil for anything not an npub.
    static func fipsAddress(npub: String) -> String? {
        // decode skips the checksum: a mistyped npub must not become a
        // stranger's address.
        guard Bech32.hasValidChecksum(npub), let decoded = Bech32.decode(npub),
              decoded.hrp == "npub", decoded.data.count == 32 else { return nil }
        let digest = Array(SHA256.hash(data: decoded.data))
        var a = in6_addr()
        withUnsafeMutableBytes(of: &a) { raw in
            raw[0] = 0xfd
            for i in 0..<15 { raw[i + 1] = digest[i] }
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &a, &text, socklen_t(text.count)) != nil else { return nil }
        return String(cString: text)
    }

    /// The key to reach `meshNpub` at: the FIPS Node key its checked binding
    /// names (it runs FIPS Node), else the mesh key itself (its NV engine, or
    /// a stranger's vault, both on the same mesh).
    static func target(meshNpub: String, boundNodes: [String: String]) -> String {
        boundNodes[meshNpub] ?? meshNpub
    }

    /// The base URL that reaches `meshNpub`'s vault through FIPS Node, in
    /// place of the engine's loopback ingress (`http://127.0.0.1:<port>/<token>`).
    /// `useDNS` (iOS): `http://<npub>.fips`, so FIPS Node's DNS resolves it,
    /// which also gives the node the key it needs to route. Otherwise (the
    /// Mac, whose FIPS Node has no DNS yet) the fd address, computed here.
    static func ingressBase(meshNpub: String, boundNodes: [String: String], useDNS: Bool) -> URL? {
        let key = target(meshNpub: meshNpub, boundNodes: boundNodes)
        guard let address = fipsAddress(npub: key) else { return nil }
        if useDNS { return URL(string: "http://\(key).fips") }
        return URL(string: "http://[\(address)]")
    }

    /// `url` is a base `ingressBase` makes: plain HTTP to an npub's `.fips`
    /// name or to an fd literal, default port, no path. For the checks that
    /// used to accept only a loopback ingress.
    /// A FIPS mesh address: IPv6 in fd00::/8, but not Tailscale's
    /// fd7a:115c:a1e0::/48, which also sits on a utun with a /128.
    static func isFipsAddress(_ text: String) -> Bool {
        let bare = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var a = in6_addr()
        guard inet_pton(AF_INET6, bare, &a) == 1 else { return false }
        let b = withUnsafeBytes(of: a) { Array($0) }
        guard b[0] == 0xfd else { return false }
        let tailscale: [UInt8] = [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
        return Array(b[0..<6]) != tailscale
    }

    static func isFipsNodeBase(_ url: URL) -> Bool {
        guard url.scheme == "http", url.port == nil, url.path.isEmpty || url.path == "/",
              url.query == nil, url.user == nil, let host = url.host?.lowercased() else { return false }
        if host.hasSuffix(".fips") {
            let npub = String(host.dropLast(5))
            return fipsAddress(npub: npub) != nil
        }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return isFipsAddress(bare) && !bare.contains("%")
    }
}

/// What the app does when FIPS Node's state settles. Pure, so the switch and the hand back are tested.
enum FipsNodeSwitchLogic {
    enum Step: Equatable {
        case none
        /// Move to FIPS Node: stop the engine (iOS, kiosk mode too), close
        /// the mesh door, open the fd listener, restart the relay.
        case handOver(address: String)
        /// FIPS Node is running but a copy is moving: ask again when it ends.
        case waitForIdle
        /// FIPS Node got a new fd address (reset or reinstall): reopen the
        /// fd listener there and restart the relay.
        case readdress(address: String)
        /// FIPS Node stopped: back to the engine at once, no waiting (it is
        /// the only path left), fd listener closed, relay restarted.
        case handBack
    }

    /// `busy`: a copy or the Mac's full-history sync is running. The switch
    /// never moves a copy mid-flight; the hand back never waits.
    static func step(route: FipsNodeRoute, probe: FipsNodeState, busy: Bool) -> Step {
        switch (route, probe) {
        case let (.engine, .running(_, address)):
            return busy ? .waitForIdle : .handOver(address: address)
        case let (.fipsNode(had), .running(_, address)):
            guard had != address else { return .none }
            return busy ? .waitForIdle : .readdress(address: address)
        case (.fipsNode, _):
            return .handBack
        case (.engine, _):
            return .none
        }
    }
}

/// Browser-relay push over FIPS Node: plain NIP-01 on the page's mesh
/// port 80 (web-relay/src/fips/mesh-door.js), which takes the owner's own
/// signed events and nothing else. The answer has libnvfips relay_push's
/// shape, so BrowserRelaySender reads it the same way.
enum FipsNodeRelayPush {
    /// The websocket URL of the page at `pageNpub` (iOS: through FIPS Node DNS).
    static func pageURL(pageNpub: String, useDNS: Bool) -> URL? {
        guard let base = FipsNodeRouteLogic.ingressBase(meshNpub: pageNpub, boundNodes: [:], useDNS: useDNS),
              var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = "ws"
        c.path = "/"
        return c.url
    }

    /// One `["EVENT", …]` frame per signed event, with its id; nil when
    /// `eventsJSON` is not a list (or one) of events with ids.
    static func frames(eventsJSON: String) -> [(id: String, frame: String)]? {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(eventsJSON.utf8)) else { return nil }
        let events: [[String: Any]]
        if let list = parsed as? [[String: Any]] { events = list } else if let one = parsed as? [String: Any] { events = [one] } else { return nil }
        var out: [(id: String, frame: String)] = []
        for event in events {
            guard let id = event["id"] as? String,
                  let data = try? JSONSerialization.data(withJSONObject: ["EVENT", event]),
                  let frame = String(data: data, encoding: .utf8) else { return nil }
            out.append((id, frame))
        }
        return out.isEmpty ? nil : out
    }

    /// An `["OK", id, accepted, message]` answer, or nil for anything else.
    static func ack(_ text: String) -> (id: String, accepted: Bool, message: String)? {
        guard let a = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any], a.count >= 3,
              a[0] as? String == "OK", let id = a[1] as? String, let accepted = a[2] as? Bool else { return nil }
        return (id, accepted, a.count > 3 ? (a[3] as? String ?? "") : "")
    }

    /// The result JSON, in relay_push's shape (BrowserRelaySender.PushResult).
    static func result(ids: [String], acks: [(id: String, accepted: Bool, message: String)], error: String?) -> String {
        let byID = Dictionary(acks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = ids.compactMap { byID[$0] }
        let notAccepted = ids.filter { byID[$0]?.accepted != true }
        var o: [String: Any] = [
            "ok": error == nil && notAccepted.isEmpty,
            "attempts": 1,
            "acks": ordered.map { ["id": $0.id, "accepted": $0.accepted, "message": $0.message] },
            "not_accepted": notAccepted,
        ]
        if let error { o["error"] = error }
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }
}

/// What a switch does to the rest of the app. The live one is
/// `FipsNodeSwitch`; tests record the calls.
protocol FipsNodeSwitchEffects: AnyObject {
    /// A copy or the Mac's full-history sync is running now.
    func busy() -> Bool
    /// The Mac's full-history sync alone is running now (iOS; false on the
    /// Mac). It still holds the switch after a stuck mesh copy is cancelled.
    func macSyncBusy() -> Bool
    /// The app's Mesh switch is on. Off, the fd listener stays closed.
    func meshOn() -> Bool
    /// Moving to FIPS Node: stop NV's engine (iOS, kiosk mode too: FIPS
    /// way only; the Mac keeps its engine as the strangers' door) and close
    /// the relay's mesh door with it (SetMeshServingC(0)).
    func stopEngine()
    /// Back on the engine: start again what was running before (kiosk mode
    /// the owner wants, sharing while open).
    func resumeEngine()
    /// haven-go's fd listener (SetMeshFdListenC): open at `address`, or
    /// closed with nil.
    func listenFd(address: String?)
    /// The relay dials the home Mac once per start: restart it on the new path.
    func restartRelay()
    /// Where the running mesh copy is (stage, bytes, items), nil when none
    /// runs. A mark that stays the same for `FipsNodeSwitcher.stallAfter`
    /// is a stuck copy.
    func copyMark() -> String?
    /// Cancel the stuck mesh copy. It resumes later on the new path.
    func cancelCopy()
}

/// Applies `FipsNodeSwitchLogic` steps in order. Not thread-safe: the live
/// switch calls it on the main actor.
final class FipsNodeSwitcher {
    private let effects: FipsNodeSwitchEffects
    private(set) var route: FipsNodeRoute = .engine
    /// The last settled probe state, kept while a copy delays the switch.
    private(set) var waiting: FipsNodeState?
    /// A mesh copy that makes no progress this long is cancelled and the
    /// switch goes ahead: on LogePhone a copy to an unreachable Mac held
    /// it 11 minutes, with both nodes up (Tron, MESHIGN_FIRST_DEVICE_RUN_LOGS bug 1).
    static let stallAfter: TimeInterval = 60
    private let now: () -> Date
    /// The copy's last mark and when it last changed, while waiting.
    private var mark: (value: String, since: Date)?

    init(effects: FipsNodeSwitchEffects, now: @escaping () -> Date = Date.init) {
        self.effects = effects
        self.now = now
    }

    /// FIPS Node's state settled on `probe`. Returns the step taken.
    @discardableResult
    func settled(_ probe: FipsNodeState) -> FipsNodeSwitchLogic.Step {
        var step = FipsNodeSwitchLogic.step(route: route, probe: probe, busy: effects.busy())
        if step == .waitForIdle, copyStalled() {
            effects.cancelCopy()
            // The cancel waits its own 60 s again if the Mac sync holds on.
            mark = nil
            step = FipsNodeSwitchLogic.step(route: route, probe: probe, busy: effects.macSyncBusy())
        }
        waiting = step == .waitForIdle ? probe : nil
        if waiting == nil { mark = nil }
        switch step {
        case .none, .waitForIdle:
            break
        case let .handOver(address):
            // The path first, so nothing started from here on picks the engine.
            route = .fipsNode(address: address)
            FipsNodePath.set(route)
            effects.stopEngine()
            effects.listenFd(address: effects.meshOn() ? address : nil)
            effects.restartRelay()
        case let .readdress(address):
            route = .fipsNode(address: address)
            FipsNodePath.set(route)
            effects.listenFd(address: effects.meshOn() ? address : nil)
            effects.restartRelay()
        case .handBack:
            route = .engine
            FipsNodePath.set(route)
            effects.listenFd(address: nil)
            effects.resumeEngine()
            effects.restartRelay()
        }
        return step
    }

    /// The Mesh switch moved: with FIPS Node running, the fd listener
    /// opens with it on and closes with it off. Nothing to do on the engine.
    func meshSwitchChanged() {
        guard case let .fipsNode(address) = route else { return }
        effects.listenFd(address: effects.meshOn() ? address : nil)
    }

    /// The mesh copy holding the switch has not moved for `stallAfter`.
    /// Only a mesh copy has a mark: the Mac's full-history sync still holds
    /// the switch until it ends, also after a stuck copy is cancelled.
    private func copyStalled() -> Bool {
        guard let current = effects.copyMark() else {
            mark = nil
            return false
        }
        let t = now()
        guard let last = mark, last.value == current else {
            mark = (current, t)
            return false
        }
        return t.timeIntervalSince(last.since) >= Self.stallAfter
    }

    /// Asked again while a switch waits for a copy to end.
    @discardableResult
    func retryIfWaiting() -> FipsNodeSwitchLogic.Step? {
        guard let waiting else { return nil }
        return settled(waiting)
    }
}

extension FipsNodeRelayPush {
    /// Sends `frames` on a websocket to `url` and collects their OKs until
    /// all are in or `timeout` passes. The deadline cancels the socket
    /// itself: `receive()` ignores Swift task cancellation, so a page that
    /// never answers would otherwise hold the push for good (Tron, #3501).
    static func exchange(url: URL, frames: [(id: String, frame: String)], timeout: TimeInterval)
        async -> (acks: [(id: String, accepted: Bool, message: String)], error: String?) {
        let ids = frames.map(\.id)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.webSocketTask(with: url)
        let deadline = DispatchWorkItem { task.cancel(with: .goingAway, reason: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer {
            deadline.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }
        task.resume()
        var acks: [(id: String, accepted: Bool, message: String)] = []
        do {
            for frame in frames { try await task.send(.string(frame.frame)) }
            while acks.count < ids.count {
                let message = try await task.receive()
                if case let .string(text) = message, let ack = ack(text), ids.contains(ack.id),
                   !acks.contains(where: { $0.id == ack.id }) {
                    acks.append(ack)
                }
            }
        } catch {
            let late = acks.count < ids.count ? "the browser vault did not answer every note in time" : nil
            return (acks, late ?? "over FIPS Node: \(error.localizedDescription)")
        }
        return (acks, nil)
    }
}
