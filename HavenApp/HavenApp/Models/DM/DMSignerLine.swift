import Foundation

/// The messages of one kind (gift wraps, or NIP-04) that go to the signer one
/// at a time. Each kind has its own line: a signer that opens NIP-17 but
/// never answers for NIP-04 must not hold up the other.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMSignerLine {
    /// Parks the line while the signer is not answering.
    private(set) var gate = SignerWaitGate()
    /// Automatic rounds since the signer last answered.
    var attempt = 0
    /// The next automatic round.
    var retry: Task<Void, Never>?
    /// How often each message got no answer.
    private var silences: [String: Int] = [:]

    func mayAsk(_ id: String) -> Bool { gate.mayAsk(id) }

    mutating func probe(_ id: String) { gate.probe(id) }

    mutating func noAnswer(_ id: String) {
        silences[id, default: 0] += 1
        gate.noAnswer()
    }

    /// True when every waiting message may go to the signer again.
    mutating func answered(_ id: String) -> Bool {
        silences[id] = nil
        return gate.answered(id)
    }

    /// Newest first, but one the signer didn't answer about goes behind the
    /// rest: always asking about that one first would hold up all the others.
    func goesBefore(_ a: (id: String, at: Int64), _ b: (id: String, at: Int64)) -> Bool {
        let (x, y) = (silences[a.id] ?? 0, silences[b.id] ?? 0)
        return x == y ? a.at > b.at : x < y
    }
}
