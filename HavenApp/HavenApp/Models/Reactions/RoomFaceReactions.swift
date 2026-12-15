import Foundation

/// Reactions in a voice room, drawn on the sender's face where the mute mark
/// sits (Logen e11876a8): each one appears, stays `shown` seconds, then fades;
/// a newer one from the same person replaces it and starts over. Pure, so the
/// rules are testable. Livestreams still float bubbles (ReactionBurst).
/// Times are seconds since 1970. Wire: ReactionWire.RoomReaction.
struct RoomFaceReactions {
    /// How long a reaction stays on a face before it fades.
    static let shown: TimeInterval = 2.5
    /// Senders and remembered nonces each stay under this; past it the oldest half goes.
    static let memoryMax = 2000

    /// What one face shows now. `key` changes with every reaction, so the
    /// view can play the appear animation again for a repeat of the same emoji.
    struct Face: Equatable {
        let key: String
        let emoji: String
        let custom: CustomEmoji?
        let at: TimeInterval
        let mine: Bool
    }

    private(set) var faces: [String: Face] = [:]
    private var seen = Set<String>()
    private var seenOrder: [String] = []
    private var senders: [String: [TimeInterval]] = [:]
    private var counter = 0

    init() {}

    /// Whether `from` may react now: under ReactionBurst's 5 in any 2 s.
    func allows(_ from: String, now: TimeInterval) -> Bool {
        (senders[from] ?? []).filter { now - $0 < ReactionBurst.senderWindow }.count < ReactionBurst.senderMax
    }

    /// Takes one reaction in. -> true when a face changes. Drops: an empty
    /// sender, a repeat of the same sender and nonce (one packet on two
    /// topics, a resend), and a sender over 5 in 2 s (yours included).
    @discardableResult
    mutating func add(from: String, _ r: ReactionWire.RoomReaction, mine: Bool, now: TimeInterval) -> Bool {
        guard !from.isEmpty else { return false }
        if let n = r.nonce {
            let id = from + ":" + n
            guard !seen.contains(id) else { return false }
            guard allows(from, now: now) else { return false }
            if seen.insert(id).inserted { seenOrder.append(id) }
        } else {
            guard allows(from, now: now) else { return false }
        }
        senders[from] = (senders[from] ?? []).filter { now - $0 < ReactionBurst.senderWindow } + [now]
        counter += 1
        faces[from] = Face(key: "\(from):\(counter)", emoji: r.emoji, custom: r.custom, at: now, mine: mine)
        trim(now: now)
        return true
    }

    /// The faces showing a reaction at `now`.
    func live(at now: TimeInterval) -> [String: Face] {
        faces.filter { now - $0.value.at < Self.shown }
    }

    /// When the next reaction fades, or nil when none is up (no timer runs then).
    func nextFade(at now: TimeInterval) -> TimeInterval? {
        live(at: now).values.map { $0.at + Self.shown }.min()
    }

    /// Forgets everything (leaving the room).
    mutating func clear() { self = RoomFaceReactions() }

    private mutating func trim(now: TimeInterval) {
        faces = live(at: now)
        if seen.count > Self.memoryMax {
            seenOrder = Array(seenOrder.suffix(Self.memoryMax / 2))
            seen = Set(seenOrder)
        }
        if senders.count > Self.memoryMax {
            senders = senders.filter { _, ts in ts.contains { now - $0 < ReactionBurst.senderWindow } }
        }
    }

    /// For tests: how much it remembers.
    var memory: (seen: Int, senders: Int) { (seen.count, senders.count) }
}
