import Foundation

/// The FIPS call door (libnvfips `NvFipsCall*`, nvfips.h), for iPhone and Mac.
///
/// Used by the calls code only after the call was accepted on either side:
/// `callAllow` lets the engine punch a direct link to the other person's
/// mesh device key, for this call only (their public IP, never a LAN
/// address), and opens the door. `callOpen` gives the loopback UDP port the
/// call's WebRTC uses as its one candidate. `callRevoke` ends it and drops
/// the link; call it from every `release()`.
///
/// No seed fallback: a punch that never goes direct, or a direct link that
/// drops, shows up in `calls()` as `failed` with a reason, and the engine has
/// already revoked the grant. Media packets must stay under ~1100 bytes (the
/// mesh MTU); bigger ones are dropped.
///
/// Every call here blocks (up to 10 s for allow/revoke): they are async and
/// run off the main thread.
enum FipsCallBridge {
    /// Mirrors the codes in fips-v2-android (lib.rs, call.rs).
    enum Failure: Error, Equatable {
        case notRunning        // -3: the mesh engine is off
        case unsupported       // -2: engine not in own-devices mode
        case badNpub           // -6
        case busy              // -11: another call is open
        case noCall            // -12: not the open call
        case other(Int32)

        init(code: Int32) {
            switch code {
            case -2: self = .unsupported
            case -3: self = .notRunning
            case -6: self = .badNpub
            case -11: self = .busy
            case -12: self = .noCall
            default: self = .other(code)
            }
        }
    }

    struct Call: Decodable, Equatable {
        enum State: String, Decodable { case punching, direct, failed }
        var call_id: String
        var npub: String
        var state: State
        /// Why it failed: "no direct path" or "connection lost".
        var reason: String?
        var rx_bytes: UInt64
        var tx_bytes: UInt64
        var dropped: UInt64
    }

    /// After Accept: allow the punch to `deviceNpub` (the other side's mesh
    /// device key from the verified `fips` tag, never their account key) for
    /// `callId`. `dial` on the caller's side. Calling it again for the same
    /// call is harmless.
    static func callAllow(deviceNpub: String, callId: String, dial: Bool) async throws {
        let rc = await offMain { NvFipsCallAllow(deviceNpub, callId, dial ? 1 : 0) }
        if rc != 0 { throw Failure(code: rc) }
    }

    /// The loopback UDP port for `callId`'s media.
    static func callOpen(callId: String) async throws -> UInt16 {
        let rc = await offMain { NvFipsCallOpen(callId) }
        guard rc > 0, let port = UInt16(exactly: rc) else { throw Failure(code: rc) }
        return port
    }

    /// End `callId`: door closed, grant revoked, link dropped. Safe to call
    /// more than once, and for a call that never opened.
    static func callRevoke(callId: String) async {
        let rc = await offMain { NvFipsCallRevoke(callId) }
        if rc != 0 { NSLog("FipsCallBridge: revoke %@ failed: %d", callId, rc) }
    }

    /// The open call, if any, with its link state.
    static func calls() async -> [Call] {
        let raw: String? = await offMain {
            guard let p = NvFipsCallsJSON() else { return nil }
            defer { NvFipsFreeString(p) }
            return String(cString: p)
        }
        return parse(raw)
    }

    struct Calls: Decodable { var calls: [Call] }

    static func parse(_ raw: String?) -> [Call] {
        guard let data = raw?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Calls.self, from: data) else { return [] }
        return decoded.calls
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .userInitiated) { work() }.value
    }
}
