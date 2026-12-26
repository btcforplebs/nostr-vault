import Foundation

/// A kind 7 reaction to a DM (inside a gift wrap, NIP-17) or to a group
/// message (NIP-29, `h`-tagged). Shown as chips on the bubble's corner;
/// never counted as a message, never unread, never an alert.
struct MessageReaction: Codable, Equatable {
    /// The reaction's own id: its rumor id in a DM, its event id in a group.
    let id: String
    /// The message it is on: the last `e` tag (NIP-25). For a DM that is the
    /// message's rumor id (`DMMessage.rumorId`), for a group the kind 9 id.
    let target: String
    let pubkey: String
    let content: String
    /// Kept for a NIP-30 custom emoji (`emoji` tag), which `ReactionGrouping` reads.
    let tags: [[String]]
    let createdAt: Int64
    /// The gift wrap a DM reaction came in, so it is not opened again on
    /// the next launch. Nil in a group.
    var wrapId: String? = nil

    init?(id: String, pubkey: String, content: String, tags: [[String]], createdAt: Int64, wrapId: String? = nil) {
        guard let target = tags.last(where: { $0.count >= 2 && $0[0] == "e" })?[1],
              Self.isHex64(target), Self.isHex64(id) else { return nil }
        self.id = id
        self.target = target.lowercased()
        self.pubkey = pubkey.lowercased()
        self.content = content
        // Only the emoji tag is needed to draw it; the rest is not kept.
        self.tags = tags.filter { $0.first == "emoji" }
        self.createdAt = createdAt
        self.wrapId = wrapId
    }

    private static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
}

extension ReactionGrouping.Group {
    /// Whether a message reaction's custom emoji may load its picture: only
    /// when you or someone you follow sent it.
    func pictureMayLoad(me: String, follows: Set<String>) -> Bool {
        custom != nil && reactorPubkeys.contains { $0 == me.lowercased() || follows.contains($0) }
    }

    /// Its `:name:`, cut to fit a chip.
    var shortName: String { emoji.count > 14 ? emoji.prefix(12) + "…:" : emoji }
}

/// The reactions in one conversation or group, by the message they are on.
/// Each reaction once (by id), and one per person per emoji on a message: a
/// client that sends the same reaction twice shows it once.
///
/// A reaction taken back (kind 5 by its author) leaves a tombstone, so the
/// reaction does not come back when its wrap or event is read again, or
/// arrives after the delete (DM wraps open newest first).
struct MessageReactionSet: Codable, Equatable {
    private(set) var byTarget: [String: [MessageReaction]] = [:]
    /// Reactions taken back: reaction id → who took it back, and the wraps
    /// involved (so a launch does not open them again).
    private(set) var tombstones: [String: Tombstone] = [:]
    /// Most kept per conversation, so the DM cache stays small; the oldest go first.
    static let cap = 2_000

    struct Tombstone: Codable, Equatable {
        let pubkey: String
        var wrapIds: [String]
        let at: Int64
    }

    init() {}

    enum CodingKeys: String, CodingKey { case byTarget, tombstones }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        byTarget = try c.decodeIfPresent([String: [MessageReaction]].self, forKey: .byTarget) ?? [:]
        tombstones = try c.decodeIfPresent([String: Tombstone].self, forKey: .tombstones) ?? [:]
    }

    var count: Int { byTarget.values.reduce(0) { $0 + $1.count } }

    /// Every gift wrap a reaction or a delete came in.
    var wrapIds: [String] {
        byTarget.values.flatMap { $0.compactMap(\.wrapId) } + tombstones.values.flatMap(\.wrapIds)
    }

    /// Adds `reaction`; false when it (or the same person's same emoji on
    /// the same message) was already there, or its author took it back.
    @discardableResult
    mutating func insert(_ reaction: MessageReaction) -> Bool {
        if var t = tombstones[reaction.id], t.pubkey == reaction.pubkey {
            if let w = reaction.wrapId, !t.wrapIds.contains(w) { t.wrapIds.append(w); tombstones[reaction.id] = t }
            return false
        }
        let list = byTarget[reaction.target, default: []]
        guard !list.contains(where: {
            $0.id == reaction.id || ($0.pubkey == reaction.pubkey && $0.content == reaction.content && $0.tags == reaction.tags)
        }) else { return false }
        byTarget[reaction.target] = list + [reaction]
        if count > Self.cap { dropOldest() }
        return true
    }

    /// A kind 5 from `pubkey` taking back reactions `ids`: only their own
    /// reactions go. True when one was showing.
    @discardableResult
    mutating func delete(_ ids: [String], by pubkey: String, wrapId: String? = nil, at: Int64) -> Bool {
        let who = pubkey.lowercased()
        var removed = false
        for raw in ids {
            let id = raw.lowercased()
            var wraps = tombstones[id]?.wrapIds ?? []
            if let wrapId, !wraps.contains(wrapId) { wraps.append(wrapId) }
            if let (target, r) = byTarget.lazy.compactMap({ t, list in list.first { $0.id == id }.map { (t, $0) } }).first {
                // Someone else's delete can't take your reaction away.
                guard r.pubkey == who else { continue }
                if let w = r.wrapId, !wraps.contains(w) { wraps.append(w) }
                byTarget[target]?.removeAll { $0.id == id }
                if byTarget[target]?.isEmpty == true { byTarget[target] = nil }
                removed = true
            }
            if tombstones[id] == nil || tombstones[id]?.pubkey == who {
                tombstones[id] = Tombstone(pubkey: who, wrapIds: wraps, at: at)
            }
        }
        if tombstones.count > Self.cap,
           let oldest = tombstones.min(by: { $0.value.at < $1.value.at })?.key {
            tombstones[oldest] = nil
        }
        return removed
    }

    /// The reactions on `target`, oldest first.
    func on(_ target: String) -> [MessageReaction] {
        (byTarget[target.lowercased()] ?? []).sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// `pubkey`'s own reactions on `target` (what Remove takes back).
    func mine(on target: String, me pubkey: String) -> [MessageReaction] {
        on(target).filter { $0.pubkey == pubkey.lowercased() }
    }

    /// The chips for `target`: one per emoji, most used first (ReactionGrouping).
    func chips(on target: String) -> [ReactionGrouping.Group] {
        ReactionGrouping.groups(tagged: on(target).map {
            (content: $0.content, pubkey: $0.pubkey, createdAt: $0.createdAt, tags: $0.tags)
        })
    }

    private mutating func dropOldest() {
        guard let oldest = byTarget.values.flatMap({ $0 }).min(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) else { return }
        byTarget[oldest.target]?.removeAll { $0.id == oldest.id }
        if byTarget[oldest.target]?.isEmpty == true { byTarget[oldest.target] = nil }
    }
}
