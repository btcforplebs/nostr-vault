import Foundation

/// The messages of one kind (gift wraps, or NIP-04) that go to the signer one
/// at a time. Each kind has its own line: a signer that opens NIP-17 but
/// never answers for NIP-04 must not hold up the other.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMSignerLine {
    typealias Item = (id: String, at: Int64, large: Bool)

    /// Parks the line while the signer is not answering.
    private(set) var gate = SignerWaitGate()
    /// Automatic rounds since the signer last answered.
    var attempt = 0
    /// The next automatic round.
    var retry: Task<Void, Never>?
    /// How often each message got no answer.
    private var silences: [String: Int] = [:]
    /// Large messages asked about again in this round: one at most, or every
    /// round would hold up new messages for as many timeouts.
    private var largeAgain = false
    private var allLarge = false

    /// A signer's relay drops a request over its limit (often 64 KB) and
    /// nobody says so: it looks the same as a signer that is offline. The
    /// request is the message encrypted once more, up to 1.7 times its size;
    /// 16,000 bytes also fits a relay that takes 32 KB.
    static func isLarge(_ content: String) -> Bool { content.utf8.count > 16_000 }

    func mayAsk(_ id: String, large: Bool = false) -> Bool {
        guard gate.mayAsk(id) else { return false }
        return !large || silences[id] == nil || !largeAgain || allLarge
    }

    mutating func probe(_ id: String) { gate.probe(id) }

    /// A new round. `userAsked`: every large message gets another try.
    mutating func startRound(userAsked: Bool) {
        largeAgain = false
        allLarge = userAsked
    }

    /// `large`: silence about it says nothing about the signer, so the others
    /// go on. As the probe it leaves the line parked, as it was.
    mutating func noAnswer(_ id: String, large: Bool = false) {
        if large, silences[id] != nil { largeAgain = true }
        silences[id, default: 0] += 1
        if !large || gate.probeId == id { gate.noAnswer() }
    }

    /// True when every waiting message may go to the signer again.
    mutating func answered(_ id: String) -> Bool {
        silences[id] = nil
        return gate.answered(id)
    }

    /// Newest first, but one the signer didn't answer about goes behind the
    /// rest: always asking about that one first would hold up all the others.
    /// A large one counts as three times unanswered from the start.
    func goesBefore(_ a: Item, _ b: Item) -> Bool {
        let (x, y) = (weight(a), weight(b))
        return x == y ? a.at > b.at : x < y
    }

    private func weight(_ item: Item) -> Int { (silences[item.id] ?? 0) + (item.large ? 3 : 0) }
}
