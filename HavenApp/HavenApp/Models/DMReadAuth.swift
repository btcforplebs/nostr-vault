import Foundation

/// NIP-42 on one connection that reads DMs. Some DM relays (relay.damus.io,
/// nostr.wine, a Haven inbox) hand gift wraps only to the reader they are
/// addressed to: the REQ is closed with "auth-required: …" until the reader
/// AUTHs. The external DM fetch only handled EVENT, so whatever a stranger
/// sent only to such a relay never reached Requests (11-01).
///
/// One AUTH per connection at most, never a loop: a relay that turns the AUTH
/// down, or closes the REQ again after accepting it, is given up on, and the
/// caller remembers that for the rest of the app session (`mayAuth` false) so
/// a remote signer is not asked again on every foreground.
///
/// Only an account with its key in the app signs by itself (`auto`). For a
/// bunker the read never sends the signer a request on its own (Logen,
/// 11-30): it says `.ask` once, the relay shows "Asks to sign in", and the
/// relay page's "Sign in now" calls `signManually`.
///
/// Free of app types so `MediaLogicTests` can compile it.
struct DMReadAuth {
    enum Step: Equatable {
        case none
        /// Sign a kind 22242 for this challenge and hand its id to `authSent`.
        case sign(challenge: String)
        /// The relay wants a sign-in this account doesn't do by itself
        /// (bunker): show "Asks to sign in" and wait for "Sign in now".
        case ask
        /// The AUTH was accepted: send these REQs again.
        case resend([String])
        /// Stop asking this relay for the session.
        case giveUp(String)
        /// The relay ended the sign-in of a connection kept from an earlier
        /// fetch: close it. The next fetch dials and asks again.
        case signInEnded
    }

    private enum Phase: Equatable { case idle, signing, sent(String), accepted, done }

    /// The give-up reason when the app never signed: not a refusal by the relay.
    static let notSigned = "not signed"

    let mayAuth: Bool
    /// Sign without a tap: the key is in the app.
    let auto: Bool
    private(set) var challenge: String?
    private var phase: Phase = .idle
    private var asked = false
    private var reused = false
    private var reqs: [String: String] = [:]   // sub id -> REQ text
    private var waiting: [String] = []          // sub ids closed for auth, in order

    init(mayAuth: Bool, auto: Bool = true) {
        self.mayAuth = mayAuth
        self.auto = auto
    }

    /// "Sign in now" would sign on this connection: a challenge is here, a
    /// REQ waits for it and nothing was signed yet.
    var maySignManually: Bool {
        mayAuth && phase == .idle && !waiting.isEmpty && challenge != nil
    }

    /// "Sign in now": sign the waiting challenge, once.
    mutating func signManually() -> Step {
        guard maySignManually, let challenge else { return .none }
        phase = .signing
        return .sign(challenge: challenge)
    }

    /// The relay let this connection in: later fetches can read on it.
    var isSignedIn: Bool { phase == .accepted }

    /// Nothing signed on this connection yet: a relay that wants a sign-in
    /// will still ask for it here.
    var mayStillAsk: Bool { mayAuth && phase == .idle }

    /// The signer was never asked (the app wasn't in front): nothing to wait
    /// for, and a later tap may still sign here.
    mutating func signNotAsked() {
        if phase == .signing { phase = .idle }
    }

    /// Waiting for the signer itself, not the relay.
    var isSigning: Bool { phase == .signing }

    /// The read is over: forget its REQs. Returns their sub ids, to CLOSE.
    mutating func endRead() -> [String] {
        defer { reqs = [:]; waiting = [] }
        return reqs.keys.sorted()
    }

    /// Another fetch reads on this signed-in connection.
    mutating func beginReuse() { reused = true }

    /// True while an AUTH is being signed or answered: the connection should
    /// stay open a little longer than a plain read.
    var isAuthenticating: Bool {
        switch phase {
        case .signing, .sent: return true
        default: return false
        }
    }

    /// A REQ was closed for auth and no challenge has come yet. Some relays
    /// send CLOSED before their AUTH challenge: the read isn't over, the
    /// challenge is still on its way (the caller's timer ends the wait).
    var isAwaitingChallenge: Bool {
        mayAuth && phase == .idle && !waiting.isEmpty && challenge == nil
    }

    /// Remember a REQ so it can be sent again after the AUTH.
    mutating func sent(subId: String, req: String) { reqs[subId] = req }

    /// This REQ was answered and closed: nothing to send again.
    mutating func ended(subId: String) { reqs[subId] = nil }

    /// Feed every non-EVENT frame from the relay through here.
    mutating func receive(type: String, json: [Any]) -> Step {
        switch type {
        case "AUTH":
            guard let value = json.count > 1 ? json[1] as? String : nil, !value.isEmpty else { return .none }
            challenge = value
            return startIfReady()
        case "CLOSED":
            guard let subId = json.count > 1 ? json[1] as? String : nil, reqs[subId] != nil else { return .none }
            let reason = (json.count > 2 ? json[2] as? String : nil) ?? ""
            // Only your own relays get this far with a sign-in (`mayAuth`).
            guard AuthRequired.asks(reason) else { return .none }
            switch phase {
            case .accepted:
                // Closed again after the relay let us in: AUTH can't help here.
                phase = .done
                // It did help on an earlier fetch: the sign-in ran out.
                if reused { return .signInEnded }
                return .giveUp("still closed after AUTH: \(reason)")
            case .done:
                return .none
            case .idle, .signing, .sent:
                if !waiting.contains(subId) { waiting.append(subId) }
                return startIfReady()
            }
        case "OK":
            guard case .sent(let authId) = phase,
                  let id = json.count > 1 ? json[1] as? String : nil, id == authId else { return .none }
            let accepted = (json.count > 2 ? json[2] as? Bool : nil) ?? false
            guard accepted else {
                phase = .done
                let note = (json.count > 3 ? json[3] as? String : nil) ?? ""
                return .giveUp("AUTH refused: \(note)")
            }
            phase = .accepted
            let again = waiting.compactMap { reqs[$0] }
            waiting = []
            return .resend(again)
        default:
            return .none
        }
    }

    /// The signed AUTH went to the relay.
    mutating func authSent(id: String) {
        guard phase == .signing else { return }
        phase = .sent(id)
    }

    /// The signer didn't sign (declined, timed out, account switched).
    mutating func signFailed() -> Step {
        guard phase == .signing else { return .none }
        phase = .done
        return .giveUp(Self.notSigned)
    }

    private mutating func startIfReady() -> Step {
        guard mayAuth, phase == .idle, !waiting.isEmpty, let challenge else { return .none }
        guard auto else {
            guard !asked else { return .none }
            asked = true
            return .ask
        }
        phase = .signing
        return .sign(challenge: challenge)
    }

    /// Where the external DM fetch looks, in order: your DM inbox relays
    /// first (where DMs to you are published), then the feed's read relays,
    /// then anything else. Duplicates dropped, capped at `cap`. Read relays
    /// used to come first, so a long feed list cut the DM relays off.
    static func fetchRelays(_ groups: [[String]], cap: Int) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for relay in groups.joined() where out.count < cap {
            let key = relayKey(relay)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(relay)
        }
        return out
    }

    /// One spelling per relay URL, for comparing lists.
    static func relayKey(_ relay: String) -> String {
        relay.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    }

    /// Only your own relays get an AUTH: a counterpart's 10050 relay (which
    /// can be a Request's or a blocked sender's) could hold a remote signer
    /// to a prompt on every foreground, or pass on another relay's challenge.
    static func mayAuth(_ relay: String, own: Set<String>) -> Bool {
        own.contains(relayKey(relay))
    }
}
