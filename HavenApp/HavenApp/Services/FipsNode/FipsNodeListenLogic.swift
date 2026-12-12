import Foundation

/// The pure parts of `FipsNodeListen`, unit-tested in MediaLogicTests.
///
/// With FIPS Node running, its inbound filter lets in only the peers the
/// user added by hand, unless an app `listen`s on a port: then any mesh node
/// may reach that port and the app decides who it serves (fips-apple
/// docs/BRIDGE_CONTRACT.md "listen / unlisten"). haven-go's fd port does that
/// deciding: paired devices get the relay, everyone else the capped mesh
/// door (mesh_fd_strangers.go). Logen 2026-12-12: "anyone can read, but only
/// over the mesh, and only if the mobile vault is on". So NV listens only
/// while this phone serves (the owner's kiosk, or sharing while open), and a
/// plain reading iPhone answers no one: it starts its own copies.
enum FipsNodeListenLogic {
    /// The port NV serves the mesh on, the fd listener's port.
    static var port: Int { FipsNodeRouteLogic.meshPort }

    static func listenRequest(port: Int = port) -> String {
        #"{"v":1,"op":"listen","port":\#(port),"app":"\#(FipsNodeProbeLogic.appName)"}"#
    }

    static func unlistenRequest(port: Int = port) -> String {
        #"{"v":1,"op":"unlisten","port":\#(port),"app":"\#(FipsNodeProbeLogic.appName)"}"#
    }

    /// Whether this phone should hold the listen now: FIPS Node carries the
    /// mesh, haven-go's fd port is open, and this phone serves.
    static func wants(fdPortOpen: Bool, ownerKiosk: Bool, sharesWhileOpen: Bool) -> Bool {
        fdPortOpen && (ownerKiosk || sharesWhileOpen)
    }

    enum Reply: Equatable {
        case listening
        case unlistened
        /// The bridge's error kind: `permission_denied` (an older FIPS Node
        /// that refuses port 80), `addr_in_use`, `out_of_memory`,
        /// `not_connected`, `invalid_input`.
        case refused(String)
        /// No reply, or not a listen/unlisten reply: FIPS Node is not there,
        /// or the Mac, which does not answer these ops.
        case none
    }

    static func reply(_ data: Data?, port: Int = port) -> Reply {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = o["op"] as? String, op == "listen" || op == "unlisten" else { return .none }
        if let error = o["error"] as? String { return .refused(error) }
        guard o["port"] as? Int == port else { return .none }
        switch o["ok"] as? String {
        case "listening": return .listening
        case "unlistened": return .unlistened
        default: return .none
        }
    }

    /// `uptime_s` from a bridge `status` reply, nil when it has none.
    static func uptime(fromStatusReply data: Data?) -> UInt64? {
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["op"] as? String == "status", o["running"] as? Bool == true else { return nil }
        return (o["uptime_s"] as? NSNumber)?.uint64Value
    }

    /// The node restarted since `last` (its listens are gone): uptime fell.
    static func restarted(last: UInt64?, now: UInt64?) -> Bool {
        guard let last, let now else { return false }
        return now < last
    }

    /// What the listen side holds.
    enum Held: Equatable {
        case none
        case listening
        /// FIPS Node refused for good (an older build answers
        /// `permission_denied` for port 80). Not asked again until the node
        /// restarts (maybe updated) or serving stops and starts again: no
        /// retry storm.
        case refused(String)
    }

    /// A refusal that stands until FIPS Node restarts: the port is outside
    /// its range, or the request is bad. `not_connected`, `out_of_memory`
    /// and `addr_in_use` can clear by themselves (BRIDGE_CONTRACT.md
    /// "listen / unlisten"), so they are asked again on the next look.
    static func refusalStands(_ error: String) -> Bool {
        error == "permission_denied" || error == "invalid_input"
    }

    enum Action: Equatable {
        case none
        case listen
        case unlisten
    }

    /// The step for one refresh. `restarted`: FIPS Node's uptime fell since
    /// the last look, so a refusal is void. A held listen is sent again on
    /// every look: listening on a port already held answers `listening`, and
    /// a restart the uptime missed (it was under one look's gap) is covered.
    static func step(wants: Bool, held: Held, restarted: Bool) -> Action {
        switch (wants, held) {
        case (true, .none): return .listen
        case (true, .listening): return .listen
        case (true, .refused): return restarted ? .listen : .none
        case (false, .listening): return .unlisten
        case (false, _): return .none
        }
    }

    /// Bytes strangers moved at the fd door since the last charge. A count
    /// lower than the last one is a new door session, so all of it is new.
    static func newBytes(moved: Int64, last: Int64) -> Int64 {
        moved >= last ? moved - last : max(0, moved)
    }

    /// The door's session total after a charge: what strangers already moved
    /// at it plus what is left of today, so the door never outruns the daily
    /// budget the kiosk engine spends from too.
    static func doorTotal(moved: Int64, remaining: Int64) -> Int64 {
        max(0, moved) + max(0, remaining)
    }
}
