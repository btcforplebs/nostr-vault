import Foundation

/// Where a FIPS signer stands when the mesh can't be reached: the §1.5 table
/// of PLANS/MESHIGN_FIPS_LOGIN_SPEC. Rule: Nostr Vault never opens a relay
/// socket for a FIPS signer, under any of these states.
enum FipsSignerState: Equatable {
    /// Checking (`hello`/`auth`/`stream` under way).
    case connecting
    /// Connected through FIPS Node; signing works.
    case ready
    /// No :4240 answer and `fipsnode://` can't open.
    case notInstalled
    /// No :4240 answer, FIPS Node installed.
    case tunnelOff
    /// FIPS Node answered `api_level`: too old (or too new) for this app.
    case needsUpdate
    /// `not_paired`, or nothing pinned yet.
    case notPaired
    /// The bridge proved a different node key. Stop; no retry.
    case wrongNode
    /// Same phone: the door has no service (Meshign missing or no accounts).
    case noService
    /// Other device: the far node didn't answer.
    case unreachable(lastReached: Date?)
    /// Connected; a request waits for a tap in Meshign (up to 120 s).
    case waitingForApproval

    enum Action: Equatable {
        case none
        /// Opens the App Store page (FIPS Node isn't installed).
        case installFipsNode
        /// Opens `fipsnode://`.
        case openFipsNode
        /// Starts pairing (link A).
        case pair
        /// Opens `meshign://`.
        case openMeshign
        /// Try again now.
        case retry
    }

    enum Signing: Equatable { case on, off, queued, pending }

    /// The pill's text. `time` formats "Last reached 12:04".
    func text(time: (Date) -> String = FipsSignerState.shortTime) -> String {
        switch self {
        case .connecting: return "Connecting to Meshign over the mesh…"
        case .ready: return "Signing with Meshign"
        case .notInstalled: return "Meshign signs through FIPS Node. Install FIPS Node."
        case .tunnelOff: return "Turn on FIPS Node"
        case .needsUpdate: return "Update FIPS Node to sign with Meshign"
        case .notPaired: return "Allow Nostr Vault in FIPS Node"
        case .wrongNode: return "This isn't your FIPS Node."
        case .noService: return "Open Meshign to set up your signer"
        case .unreachable(let last):
            let head = "Can't reach your signer over the mesh."
            return last.map { "\(head) Last reached \(time($0))." } ?? head
        case .waitingForApproval: return "Waiting for Meshign to approve"
        }
    }

    var action: Action {
        switch self {
        case .notInstalled: return .installFipsNode
        case .tunnelOff: return .openFipsNode
        case .notPaired: return .pair
        case .noService: return .openMeshign
        case .unreachable: return .retry
        case .needsUpdate: return .installFipsNode
        case .connecting, .ready, .wrongNode, .waitingForApproval: return .none
        }
    }

    /// The button on the pill, when there is one.
    var actionTitle: String? {
        switch action {
        case .none: return nil
        case .installFipsNode: return self == .needsUpdate ? "Update" : "Get FIPS Node"
        case .openFipsNode: return "Open FIPS Node"
        case .pair: return "Allow"
        case .openMeshign: return "Open Meshign"
        case .retry: return "Retry"
        }
    }

    var signing: Signing {
        switch self {
        case .ready: return .on
        case .unreachable, .connecting: return .queued
        case .waitingForApproval: return .pending
        default: return .off
        }
    }

    /// Retry on a timer (with `FipsSignerStateLogic.backoff`) while in front.
    var retriesOnTimer: Bool {
        if case .unreachable = self { return true }
        return false
    }

    /// Check again when the app comes to the front or the network changes.
    /// Never for `wrongNode`: only a deliberate re-pair moves on from it.
    var retriesOnForeground: Bool {
        switch self {
        case .wrongNode, .ready, .connecting, .waitingForApproval: return false
        default: return true
        }
    }

    static func shortTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f.string(from: d)
    }
}

enum FipsSignerStateLogic {
    /// 2, 4, 8 … 60 s.
    static func backoff(attempt: Int) -> TimeInterval {
        min(60, pow(2, Double(max(1, min(attempt, 6)))))
    }

    /// The state a bridge failure means.
    static func state(for failure: FipsBridgeV2Client.Failure, installed: Bool, lastReached: Date?) -> FipsSignerState {
        switch failure {
        case .noReply: return installed ? .tunnelOff : .notInstalled
        case .notYourNode: return .wrongNode
        case .refused(let e):
            switch e {
            case "not_paired": return .notPaired
            case "no_service": return .noService
            case "api_level": return .needsUpdate
            default: return .unreachable(lastReached: lastReached)
            }
        case .badReply: return .unreachable(lastReached: lastReached)
        }
    }

    /// One reach attempt: `hello` + `auth` with the pinned node, then
    /// `stream` to the signer's node (the pinned one itself hairpins).
    /// The state, and the grant when it worked.
    static func reach(_ client: FipsBridgeV2Client, pinned: String?, signerNode: String, port: UInt16,
                      installed: Bool, lastReached: Date?) -> (FipsSignerState, FipsBridgeV2Client.StreamGrant?) {
        do {
            guard let pinned else {
                // Not paired yet: a `hello` tells "off" from "not paired".
                _ = try client.hello()
                return (.notPaired, nil)
            }
            var s = try client.connect(node: pinned)
            let grant = try client.stream(&s, npub: signerNode, port: port)
            return (.ready, grant)
        } catch let f as FipsBridgeV2Client.Failure {
            return (state(for: f, installed: installed, lastReached: lastReached), nil)
        } catch {
            return (.unreachable(lastReached: lastReached), nil)
        }
    }
}

/// Signing requests held while the signer can't be reached: memory only,
/// at most 20, each failing after 30 s (120 s once it waits for a tap).
/// Nothing goes to a relay or to disk.
struct FipsSignerQueue<ID: Hashable> {
    static var max: Int { 20 }
    static var waitLimit: TimeInterval { 30 }
    static var approvalLimit: TimeInterval { 120 }

    private(set) var held: [(id: ID, since: Date, awaitingTap: Bool)] = []

    /// False when full: the caller fails the request at once.
    mutating func hold(_ id: ID, at now: Date) -> Bool {
        guard held.count < Self.max else { return false }
        held.append((id, now, false))
        return true
    }

    mutating func awaitingTap(_ id: ID, at now: Date) {
        if let i = held.firstIndex(where: { $0.id == id }) { held[i] = (id, now, true) }
    }

    mutating func done(_ id: ID) { held.removeAll { $0.id == id } }

    /// The requests past their limit, removed; the UI says they failed and offers Retry.
    mutating func expired(at now: Date) -> [ID] {
        let out = held.filter { now.timeIntervalSince($0.since) >= ($0.awaitingTap ? Self.approvalLimit : Self.waitLimit) }
        held.removeAll { h in out.contains { $0.id == h.id } }
        return out.map(\.id)
    }

    var anyAwaitingTap: Bool { held.contains { $0.awaitingTap } }
}
