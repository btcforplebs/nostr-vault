import Foundation

/// Where a profile save (kind 0) landed: every relay it went to, and which
/// of them took it. The save sheet closes at once, so the answer is a toast
/// once every relay has answered or the wait is over: "Sent to N relays,
/// including purplepag.es and Primal", and a warning when fewer than two
/// took it (Logen 2026-12-16: a profile that lands only on obscure relays is
/// never seen by anyone else).
struct ProfileReach {
    struct Summary: Equatable {
        /// Relays that took the event, in the order they answered.
        let accepted: [String]
        /// Relays it was sent to.
        let asked: Int
        /// The profile indexers among `accepted`, as named to the user.
        let indexersReached: [String]
    }

    /// Fewer relays than this taking a profile is worth a warning.
    static let minimumAccepted = 2

    private(set) var relays: [String] = []
    private var answered = Set<String>()
    private var acceptedRelays: [String] = []
    private var started = false

    /// The relays the event is going to. Called once; later calls are ignored.
    mutating func begin(relays: [String]) {
        guard !started else { return }
        started = true
        var seen = Set<String>()
        self.relays = relays.filter { seen.insert(Self.key($0)).inserted }
    }

    /// True once every relay it went to has answered.
    var isComplete: Bool { started && relays.allSatisfy { answered.contains(Self.key($0)) } }

    /// One relay's answer. Only its first answer counts (a retry that lands
    /// later doesn't change the count already shown). NIP-01: "duplicate:"
    /// means the relay already holds it, which counts as taken.
    /// Returns true when this answer completes the tally.
    @discardableResult
    mutating func record(relay: String, success: Bool, message: String) -> Bool {
        let k = Self.key(relay)
        guard started, relays.contains(where: { Self.key($0) == k }), answered.insert(k).inserted else { return false }
        if success || message.lowercased().hasPrefix("duplicate:") { acceptedRelays.append(relay) }
        return isComplete
    }

    func summary(indexers: [String]) -> Summary {
        let took = Set(acceptedRelays.map(Self.key))
        let reached = indexers.filter { took.contains(Self.key($0)) }.map(Self.displayName)
        return Summary(accepted: acceptedRelays, asked: relays.count, indexersReached: reached)
    }

    /// The toast for `summary`: nil when no relay took it (the refused path
    /// already says so), a warning when fewer than `minimumAccepted` did.
    static func message(_ summary: Summary) -> (text: String, warning: Bool)? {
        let n = summary.accepted.count
        guard n > 0 else { return nil }
        var text = "Sent to \(n) relay\(n == 1 ? "" : "s")"
        if !summary.indexersReached.isEmpty {
            text += ", including " + summary.indexersReached.joined(separator: " and ")
        }
        guard n < minimumAccepted else { return (text, false) }
        return (text + ". Only one relay took it, so others may still see your old profile; try saving again later.", true)
    }

    /// purplepag.es and Primal by name, anything else by host.
    static func displayName(_ relay: String) -> String {
        let host = URL(string: relay.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() ?? relay
        switch host {
        case "relay.primal.net": return "Primal"
        default: return host
        }
    }

    static func key(_ url: String) -> String {
        var k = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while k.hasSuffix("/") { k.removeLast() }
        return k
    }
}
