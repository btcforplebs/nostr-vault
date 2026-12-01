import Foundation

/// Which path a call's media takes (plan §3 "Mixing"): FIPS when both sides
/// put a `fips` tag on their offer/answer and the other's proof checks out
/// (native ↔ native voice), else plain WebRTC with STUN only (web, other
/// NIP-AC apps, video, an engine that is off). The privacy is the same
/// either way: after Accept each side sees the other's public IP, never a
/// LAN address; the FIPS path never falls back to a seed or to STUN, a
/// punch that fails ends the call with "no direct path".
///
/// Both sides reach the same answer from the same facts: the caller tags its
/// offer when it could take the path; the callee tags its answer only when it
/// takes it; the caller takes it only when the answer is tagged.
/// Pure Foundation (MediaLogicTests). Android twin: CallPath.kt (D3).
enum CallPath: Equatable {
    case stunOnly
    case fips(deviceNpub: String)

    /// On since the engine's call grants and door landed (F1 + F2, #2838).
    static let fipsSwitch = true

    var isFips: Bool { if case .fips = self { return true } else { return false } }

    /// Whether this side may offer the path at all: the switch, the engine
    /// up, a voice call (video packets outgrow the mesh MTU, ~1100 bytes, and
    /// the door drops them), and a call-id every platform hashes the same.
    static func mayOffer(switchOn: Bool = fipsSwitch, engineReady: Bool, type: CallMediaType, callId: String) -> Bool {
        switchOn && engineReady && type == .voice && isPlainCallId(callId)
    }

    /// Both tags there and the other side's checked: the path, with their
    /// device key. `ownTagged`: this side's offer/answer carries its tag.
    static func pick(ownTagged: Bool, remote: NIPACFipsTag?, remoteVerified: Bool) -> CallPath {
        guard ownTagged, let remote, remoteVerified else { return .stunOnly }
        return .fips(deviceNpub: remote.deviceNpub)
    }

    static func isPlainCallId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

/// The engine side of the FIPS path (F1 + F2, `FipsCallBridge`): a grant for
/// one accepted call's device key, a loopback UDP door to that peer, the
/// link state, and the revoke every end runs. `CallFipsEngine` is the app's.
@MainActor
protocol CallFipsLink: AnyObject {
    /// The mesh engine is up and can grant a call.
    var isReady: Bool { get }
    /// This device's `fips` tag for `callId` as `account`, or nil (no key).
    func ownTag(callId: String, accountPubkey: String) -> NIPACFipsTag?
    /// The tag's device signature covers this call for this account.
    func verify(_ tag: NIPACFipsTag, callId: String, accountPubkey: String) -> Bool
    /// After Accept only: allow the punch to `deviceNpub` for this call and
    /// open its door. Returns the loopback port, or the reason it can't.
    func open(deviceNpub: String, callId: String, dial: Bool) async -> Result<UInt16, CallFipsFailure>
    /// The call's link: nil while punching or direct, else why it failed.
    func failure(callId: String) async -> String?
    /// Drops the grant and the link. Safe to call more than once.
    func revoke(callId: String)
}

struct CallFipsFailure: Error, Equatable {
    let reason: String
    static let noDirectPath = CallFipsFailure(reason: "No direct path.")
}
