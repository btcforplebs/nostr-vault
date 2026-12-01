import Foundation

/// Which path a call's media takes (plan §3 "Mixing"): FIPS when both sides
/// sent a valid `fips` tag (native ↔ native), else plain WebRTC with STUN
/// only (native ↔ web, native ↔ other NIP-AC apps). The privacy is the same
/// either way: after Accept each side sees the other's public IP, never a
/// LAN address.
///
/// The FIPS path stays switched off until the engine's call grants and
/// UDP call door land (F1 + F2); until then every call is STUN-only and no
/// `fips` tag is sent. Pure Foundation (MediaLogicTests).
/// Android twin: CallPath.kt (D3).
enum CallPath: Equatable {
    case stunOnly
    case fips(deviceNpub: String)

    /// Off until Ted's engine F1 + F2 are in the pinned engine.
    static let fipsSwitch = false

    /// `localFipsReady`: this device's mesh engine is up and can grant a
    /// call. `remote`: the peer's `fips` tag, only once its device signature
    /// checked out (`CallFipsLink.verify`); nil otherwise.
    static func pick(switchOn: Bool = fipsSwitch, localFipsReady: Bool, remote: NIPACFipsTag?) -> CallPath {
        guard switchOn, localFipsReady, let remote else { return .stunOnly }
        return .fips(deviceNpub: remote.deviceNpub)
    }
}

/// The engine side of the FIPS path (plan E1-E5, Ted's F1 + F2): a grant
/// for one accepted call's device key, a loopback UDP door to that peer,
/// and the revoke every end runs. Nothing implements it until F2's
/// `callAllow` / `callOpen` / `callRevoke` are in `FipsMeshService`, and
/// `CallPath.fipsSwitch` keeps the path off until then.
@MainActor
protocol CallFipsLink: AnyObject {
    /// The mesh engine is up and can grant a call.
    var isReady: Bool { get }
    /// The tag's device signature covers `NIPACFipsTag.signedMessage`.
    func verify(_ tag: NIPACFipsTag, callId: String, accountPubkey: String) -> Bool
    /// Allow a punch with `deviceNpub` for this call only (no LAN candidate).
    func allow(deviceNpub: String, callId: String, ttlSeconds: Int)
    /// The loopback port whose datagrams reach the peer; nil if it can't open.
    func open(deviceNpub: String, callId: String) async -> UInt16?
    /// Drops the grant and the link. Safe to call more than once.
    func revoke(callId: String)
}
