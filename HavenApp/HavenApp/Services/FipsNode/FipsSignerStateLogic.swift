import Foundation

/// Where a FIPS signer stands when the mesh can't be reached: the §1.5 table
/// of PLANS/MESHIGN_FIPS_LOGIN_SPEC. Rule: Nostr Vault never opens a relay
/// socket for a FIPS signer, under any of these states.
enum FipsSignerState: Equatable {
    /// Checking (`stream` under way).
    case connecting
    /// Connected through FIPS Node; signing works.
    case ready
    /// No :4240 answer and `fipsnode://` can't open.
    case notInstalled
    /// No :4240 answer, FIPS Node installed.
    case tunnelOff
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
        case .noService: return .openMeshign
        case .unreachable: return .retry
        case .connecting, .ready, .waitingForApproval: return .none
        }
    }

    /// The button on the pill, when there is one.
    var actionTitle: String? {
        switch action {
        case .none: return nil
        case .installFipsNode: return "Get FIPS Node"
        case .openFipsNode: return "Open FIPS Node"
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
    var retriesOnForeground: Bool {
        switch self {
        case .ready, .connecting, .waitingForApproval: return false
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

    /// The state a bridge failure means. `unsupported` (the Mac bridge has
    /// no streams) counts as no FIPS Node: this app's own engine is used.
    static func state(for failure: FipsNodeBridge.Failure, installed: Bool, lastReached: Date?) -> FipsSignerState {
        switch failure {
        case .noReply, .refused("unsupported"): return installed ? .tunnelOff : .notInstalled
        case .refused("no_service"): return .noService
        case .refused, .badReply: return .unreachable(lastReached: lastReached)
        }
    }

    /// One reach attempt: a v1 `stream` to the signer's node (this node's
    /// own npub hairpins). The state, and the grant when it worked.
    static func reach(ask: (Data) throws -> Data, signerNode: String, port: UInt16,
                      installed: Bool, lastReached: Date?) -> (FipsSignerState, FipsNodeBridge.StreamGrant?) {
        do {
            return (.ready, try FipsNodeBridge.stream(npub: signerNode, port: port, ask: ask))
        } catch let f as FipsNodeBridge.Failure {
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
