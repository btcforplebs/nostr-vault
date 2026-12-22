import Foundation

/// Where a FIPSWC wallet (Zeus over the mesh) stands: the §2.7 table of
/// PLANS/FIPSWC_SPEC_2026_12_18.md. Rule: Nostr Vault never opens a relay
/// socket for a FIPSWC link, under any of these states.
/// Pure, so MediaLogicTests runs it as it is.
enum FipswcState: Equatable {
    /// Checking (`stream` under way).
    case connecting
    /// The door answered; pay and balance work.
    case ready
    /// No :4240 answer and `fipsnode://` can't open.
    case notInstalled
    /// No :4240 answer (FIPS Node off), or a Mac bridge with no streams.
    case nodeOff
    /// `stream` worked but Zeus's door isn't listening or didn't answer in
    /// `answerWait`: iOS has frozen Zeus.
    case zeusAsleep
    /// The far node didn't answer (`EHOSTUNREACH` / `ETIMEDOUT`).
    case unreachable(lastReached: Date?)
    /// The door refused the connection key (`restricted: unknown connection`,
    /// `UNAUTHORIZED`): deleted or turned off in Zeus.
    case revoked

    enum Action: Equatable {
        case none
        /// Opens the App Store page.
        case installFipsNode
        /// Opens `fipsnode://`.
        case openFipsNode
        /// Opens `zeusln://fipswc?return=nostrvault://wallet`.
        case openZeus
        /// Try again now.
        case retry
        /// Paste a new link from Zeus.
        case pairAgain
    }

    /// No door reply within this after the request went out: Zeus is asleep.
    static let answerWait: TimeInterval = 8

    func text(time: (Date) -> String = FipsSignerState.shortTime) -> String {
        switch self {
        case .connecting: return "Connecting to Zeus over the mesh…"
        case .ready: return "Zeus is connected over the mesh"
        case .notInstalled: return "Zeus connects through FIPS Node. Install FIPS Node."
        case .nodeOff: return "Turn on FIPS Node to reach Zeus"
        case .zeusAsleep: return "Zeus isn't answering. Open Zeus to wake it."
        case .unreachable(let last):
            let head = "Can't reach Zeus over the mesh."
            return last.map { "\(head) Last reached \(time($0))." } ?? head
        case .revoked: return "Zeus turned this connection off"
        }
    }

    var action: Action {
        switch self {
        case .notInstalled: return .installFipsNode
        case .nodeOff: return .openFipsNode
        case .zeusAsleep: return .openZeus
        case .unreachable: return .retry
        case .revoked: return .pairAgain
        case .connecting, .ready: return .none
        }
    }

    var actionTitle: String? {
        switch action {
        case .none: return nil
        case .installFipsNode: return "Get FIPS Node"
        case .openFipsNode: return "Open FIPS Node"
        case .openZeus: return ZeusWakeRules.openTitle
        case .retry: return "Retry"
        case .pairAgain: return "Paste a new link"
        }
    }

    /// Pay and balance are on only when ready (and while checking).
    var paysOn: Bool { self == .ready || self == .connecting }

    /// The card's step is a link to Connection & backup, where a new link
    /// from Zeus is pasted, not a button that acts in place.
    var opensConnectionSettings: Bool { action == .pairAgain }

    /// Send and Receive on the wallet card. Always on for a relay NWC link;
    /// for a FIPSWC link only while `paysOn`, so a dead mesh path greys them.
    static func sendReceiveOn(fipswc: Bool, state: FipswcState) -> Bool {
        !fipswc || state.paysOn
    }

    /// Retry on a timer (`FipsSignerStateLogic.backoff`, 2-60 s).
    var retriesOnTimer: Bool {
        if case .unreachable = self { return true }
        return false
    }

    /// Check again when the app comes to the front. Never for `revoked`:
    /// it stays off until paired again.
    var retriesOnForeground: Bool {
        switch self {
        case .nodeOff, .notInstalled, .zeusAsleep, .unreachable: return true
        case .ready, .connecting, .revoked: return false
        }
    }

    /// The state a bridge failure means. `no_service` on a stream to Zeus's
    /// port: nothing listens there, so Zeus is asleep or closed.
    static func state(for failure: FipsNodeBridge.Failure, installed: Bool, lastReached: Date?) -> FipswcState {
        switch failure {
        case .noReply, .refused("unsupported"): return installed ? .nodeOff : .notInstalled
        case .refused("no_service"): return .zeusAsleep
        case .refused, .badReply: return .unreachable(lastReached: lastReached)
        }
    }

    /// One reach: a v1 `stream` to Zeus's node and port (this phone's own
    /// npub hairpins). The state, and the grant when it worked. Never a relay.
    static func reach(ask: (Data) throws -> Data, link: FipswcLink, installed: Bool,
                      lastReached: Date?) -> (FipswcState, FipsNodeBridge.StreamGrant?) {
        do {
            return (.ready, try FipsNodeBridge.stream(npub: link.fipsNode, port: link.fipsPort, ask: ask))
        } catch let f as FipsNodeBridge.Failure {
            return (state(for: f, installed: installed, lastReached: lastReached), nil)
        } catch {
            return (.unreachable(lastReached: lastReached), nil)
        }
    }

    /// The state a door refusal (`OK false` / `CLOSED` reason, or a NIP-47
    /// error code) means, or nil when it isn't about the connection.
    static func state(forDoorRefusal reason: String) -> FipswcState? {
        let r = reason.lowercased()
        if r.hasPrefix("restricted: unknown connection") || r == "unauthorized" { return .revoked }
        return nil
    }
}

/// A FIPSWC request that never left, or never got an answer, and why. Its
/// text is the §2.7 line the wallet screen shows.
struct FipswcFailure: Error, LocalizedError, Equatable {
    let state: FipswcState
    var errorDescription: String? { state.text() }
}
