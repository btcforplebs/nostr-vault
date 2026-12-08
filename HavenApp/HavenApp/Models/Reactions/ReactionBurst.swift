import Foundation

/// Emoji reactions in voice rooms and on livestreams (voice room plan §5c,
/// RESEARCH/NV_VOICE_ROOM_WHO_BEFORE_JOIN_2026_12_08.md): one pure helper that
/// turns arrivals from either transport into a few bubbles. A port of web
/// `net/reaction-burst.js` (#3302), which holds the contract for all three
/// apps; Android twin: data/model/ReactionBurst.kt. The transports are in
/// ReactionWire.swift. Times are seconds since 1970.
struct ReactionBurst {
    // MARK: - The numbers (web REACTIONS)

    /// At most 5 from one person…
    static let senderMax = 5
    /// …in any 2 s; the rest are dropped silently.
    static let senderWindow: TimeInterval = 2
    /// The same emoji inside 3 s folds into one bubble; each arrival restarts its 3 s fade.
    static let group: TimeInterval = 3
    /// A fifth distinct emoji replaces the bubble with the smallest count (the oldest of those).
    static let maxBubbles = 4
    /// Anything older than 10 s when it arrives never floats (the first REQ answer, a rejoin).
    static let backlog: TimeInterval = 10
    /// At most one tap per 300 ms goes out.
    static let sendGap: TimeInterval = 0.3
    /// A bubble shows its first 3 senders.
    static let faces = 3
    /// At most 20 accepted per second across everyone (fresh keys walk around
    /// `senderMax`); yours always go.
    static let burstMax = 20
    /// Seen ids and tracked senders each stay under this; past it the oldest half goes.
    static let memoryMax = 2000

    static let quickReactions = ["🔥", "😂", "👏", "❤️", "😮", "🎉"]

    /// The quick bar: your default reaction first (Settings › Reactions), then
    /// the rest, 6 in all, no repeats (🎉 fills in when your default is one of them).
    static func quickBar(preferred: String) -> [String] {
        let first = oneEmoji(preferred) ?? "❤️"
        return Array(([first] + quickReactions.filter { $0 != first }).prefix(6))
    }

    /// One emoji grapheme, else nil. Never anything else: a reaction is drawn
    /// as an emoji, never as text. Web: `oneEmoji` (Extended_Pictographic or a
    /// regional indicator in a single grapheme, input at most 32 UTF-16 units).
    static func oneEmoji(_ raw: String?) -> String? {
        guard let raw, raw.utf16.count <= 32 else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count == 1, let g = s.first else { return nil }
        let pictographic = g.unicodeScalars.contains { u in
            (0x1F1E6...0x1F1FF).contains(u.value)
                || u.properties.isEmojiPresentation
                || (u.properties.isEmoji && u.value > 0x7F)
        }
        return pictographic ? s : nil
    }

    // MARK: - Input and output

    /// One arrival, from either transport. Rooms use a random id; streams the event id.
    struct Reaction: Equatable, Sendable {
        let id: String
        let from: String
        let emoji: String
        let at: TimeInterval
        let mine: Bool
    }

    struct Bubble: Identifiable, Equatable {
        /// The id of the reaction that opened it.
        let key: String
        let emoji: String
        var count: Int
        var faces: [String]
        let startAt: TimeInterval
        var lastAt: TimeInterval
        var mine: Bool
        var id: String { key }
    }

    private(set) var bubbles: [Bubble] = []
    private var seen = Set<String>()
    private var seenOrder: [String] = []
    private var senders: [String: [TimeInterval]] = [:]
    private var senderOrder: [String] = []
    private var recent: [TimeInterval] = []

    init() {}

    /// The bubbles still on screen at `now` (each lasts `group` after its last arrival), oldest first.
    func liveBubbles(at now: TimeInterval) -> [Bubble] {
        bubbles.filter { now - $0.lastAt < Self.group }
    }

    /// When the next bubble fades, or nil when none is up (no timer runs then).
    func nextFade(at now: TimeInterval) -> TimeInterval? {
        liveBubbles(at: now).map { max(now, $0.lastAt + Self.group) }.min()
    }

    /// Takes one reaction in. -> true when the screen changes. Drops: a repeat
    /// id (the same kind 7 from every relay, or your own echo), a bad emoji, a
    /// sender over 5 in 2 s, more than 20 in 1 s from everyone (not yours),
    /// anything older than 10 s.
    @discardableResult
    mutating func add(_ r: Reaction, now: TimeInterval) -> Bool {
        guard !r.id.isEmpty, !r.from.isEmpty, !seen.contains(r.id),
              let emoji = Self.oneEmoji(r.emoji) else { return false }
        trim(now: now)
        if !r.mine && now - r.at > Self.backlog {
            remember(r.id)
            return false
        }
        var mineRecent = (senders[r.from] ?? []).filter { now - $0 < Self.senderWindow }
        if mineRecent.count >= Self.senderMax {
            setSender(r.from, mineRecent)
            return false
        }
        recent = recent.filter { now - $0 < 1 }
        if !r.mine && recent.count >= Self.burstMax { return false }
        remember(r.id)
        recent.append(now)
        mineRecent.append(now)
        setSender(r.from, mineRecent)
        bubbles = liveBubbles(at: now)
        if let i = bubbles.firstIndex(where: { $0.emoji == emoji }) {
            bubbles[i].count += 1
            bubbles[i].lastAt = now
            if !bubbles[i].faces.contains(r.from) && bubbles[i].faces.count < Self.faces {
                bubbles[i].faces.append(r.from)
            }
            bubbles[i].mine = bubbles[i].mine || r.mine
            return true
        }
        if bubbles.count >= Self.maxBubbles, let out = bubbles.indices.min(by: {
            let a = bubbles[$0], b = bubbles[$1]
            return a.count < b.count || (a.count == b.count && a.startAt < b.startAt)
        }) {
            bubbles.remove(at: out)
        }
        bubbles.append(Bubble(key: r.id, emoji: emoji, count: 1, faces: [r.from],
                              startAt: now, lastAt: now, mine: r.mine))
        return true
    }

    private mutating func remember(_ id: String) {
        if seen.insert(id).inserted { seenOrder.append(id) }
    }

    /// Keeps a sender's first-seen place, like a JS Map.
    private mutating func setSender(_ key: String, _ times: [TimeInterval]) {
        if senders.updateValue(times, forKey: key) == nil { senderOrder.append(key) }
    }

    /// Keeps memory bounded however many ids or fresh keys arrive.
    private mutating func trim(now: TimeInterval) {
        if seen.count > Self.memoryMax {
            seenOrder = Array(seenOrder.suffix(Self.memoryMax / 2))
            seen = Set(seenOrder)
        }
        if senders.count > Self.memoryMax {
            senders = senders.filter { _, ts in
                guard let last = ts.last else { return false }
                return now - last < Self.senderWindow
            }
            senderOrder = senderOrder.filter { senders[$0] != nil }
            if senders.count > Self.memoryMax {
                senderOrder = Array(senderOrder.suffix(Self.memoryMax / 2))
                let keep = Set(senderOrder)
                senders = senders.filter { keep.contains($0.key) }
            }
        }
    }

    /// For tests: how much the burst remembers.
    var memory: (seen: Int, senders: Int) { (seen.count, senders.count) }
}

/// The local send throttle: one tap per 300 ms goes out.
struct ReactionSendGate {
    private var last = -Double.infinity

    mutating func allow(at now: TimeInterval) -> Bool {
        guard now - last >= ReactionBurst.sendGap else { return false }
        last = now
        return true
    }
}
