import Foundation

/// What a comment or like on the Audio tabs points at (Audio plan B7):
/// a song on Nostr by its address, or a podcast show or episode by its
/// NIP-73 ID.
///
/// - Song: NIP-22 root `A` = `kind:pubkey:d` (36787 / 31337), likes are
///   NIP-25 kind 7 with an `a` tag.
/// - Podcast: NIP-22 root `I` = `podcast:item:guid:…` (or `podcast:guid:…`
///   for a show), likes are NIP-25 kind 17 with `i`/`k` tags. Fountain
///   writes kind 1 notes with the same `i` tag, so those are read too
///   (design §2, call B: we write 1111).
///
/// Android twin: `data/audio/AudioComments.kt` with the same rules.
enum AudioCommentTarget: Hashable, Sendable {
    case track(address: String)
    case podcast(PodcastID, hint: String?)

    static let commentKind = 1111
    static let noteKind = 1
    static let reactionKind = 7
    /// NIP-25 reaction to external content (a NIP-73 ID).
    static let externalReactionKind = 17

    /// A song's target, when the address is `kind:pubkey:d` with a 64-hex key.
    init?(trackAddress: String) {
        let parts = trackAddress.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, Int(parts[0]) != nil, parts[1].count == 64,
              parts[1].allSatisfy(\.isHexDigit), !parts[2].isEmpty else { return nil }
        self = .track(address: trackAddress)
    }

    /// The tag value comments and likes name: the address or the NIP-73 ID.
    var value: String {
        switch self {
        case .track(let address): return address
        case .podcast(let id, _): return id.value
        }
    }

    /// The `k`/`K` value: the song's kind, or the NIP-73 kind.
    var kindValue: String {
        switch self {
        case .track(let address): return String(address.split(separator: ":").first ?? "")
        case .podcast(let id, _): return id.kind
        }
    }

    /// The lowercase tag name that holds `value`: `a` or `i`.
    var tagName: String {
        switch self {
        case .track: return "a"
        case .podcast: return "i"
        }
    }

    /// The song's author, for the `p`/`P` tags.
    var author: String? {
        guard case .track(let address) = self else { return nil }
        let parts = address.split(separator: ":", maxSplits: 2)
        return parts.count == 3 ? String(parts[1]).lowercased() : nil
    }

    /// Fountain's kind 1 notes are only read for podcasts.
    var readsNotes: Bool {
        if case .podcast = self { return true }
        return false
    }

    /// The like kind we write: 7 for a song event, 17 for external content.
    var likeKind: Int {
        switch self {
        case .track: return Self.reactionKind
        case .podcast: return Self.externalReactionKind
        }
    }

    // MARK: Relay filters

    /// Comments, replies, notes and likes. A reply to a comment names the
    /// item only in its uppercase root tag, so that gets its own filter.
    func filters(limit: Int = 500) -> [[String: Any]] {
        let lower = "#" + tagName, upper = "#" + tagName.uppercased()
        var lowerKinds = [Self.commentKind, Self.reactionKind, Self.externalReactionKind]
        if readsNotes { lowerKinds.insert(Self.noteKind, at: 0) }
        return [
            ["kinds": lowerKinds, lower: [value], "limit": limit],
            ["kinds": [Self.commentKind], upper: [value], "limit": limit],
        ]
    }

    // MARK: Tags we write

    private func valueTag(_ name: String, relayHint: String) -> [String] {
        switch self {
        case .track(let address):
            return relayHint.isEmpty ? [name, address] : [name, address, relayHint]
        case .podcast(let id, let hint):
            var tag = [name, id.value]
            if let hint, !hint.isEmpty { tag.append(hint) }
            return tag
        }
    }

    /// NIP-22 tags for a comment on the item, or a reply to `parent`.
    func commentTags(replyingTo parent: AudioComment? = nil, relayHint: String = "") -> [[String]] {
        var tags: [[String]] = [valueTag(tagName.uppercased(), relayHint: relayHint), ["K", kindValue]]
        if let author { tags.append(["P", author]) }
        if let parent {
            tags.append(["e", parent.id, relayHint, parent.pubkey])
            tags.append(["k", String(parent.kind)])
            tags.append(["p", parent.pubkey])
        } else {
            tags.append(valueTag(tagName, relayHint: relayHint))
            tags.append(["k", kindValue])
            if let author { tags.append(["p", author]) }
        }
        return tags
    }

    /// NIP-25 tags for a like: `a`/`p`/`k` on a song (kind 7), `i`/`k` on a
    /// podcast item (kind 17).
    func likeTags(relayHint: String = "") -> [[String]] {
        var tags: [[String]] = [valueTag(tagName, relayHint: relayHint)]
        if let author { tags.append(["p", author]) }
        tags.append(["k", kindValue])
        return tags
    }
}

/// One comment, from a kind 1111 or (podcasts) a Fountain kind 1 note.
struct AudioComment: Identifiable, Hashable, Sendable {
    let id: String
    let pubkey: String
    let kind: Int
    let content: String
    let createdAt: Int64
    /// The comment this one answers; nil when it is on the item itself.
    let parentId: String?
}

/// What people say about one item: who liked it and the comments, with
/// replies grouped under the comment they answer.
struct AudioCommentTally: Equatable, Sendable {
    /// People, not reactions: one person liking twice is one like.
    var likers: Set<String> = []
    /// Comments on the item, newest first.
    var comments: [AudioComment] = []
    /// Replies to each comment, oldest first, keyed by the comment's id.
    var replies: [String: [AudioComment]] = [:]

    var commentCount: Int { comments.count + replies.values.reduce(0) { $0 + $1.count } }
}

enum AudioComments {
    /// How far ahead of the clock an event may be dated (as for highlights):
    /// the newest are shown first, so a 2099 date would pin a comment on top.
    static let maxFutureSkew: Int64 = 600
    /// Most comments shown on one item, newest kept.
    static let maxShown = 200

    /// Sorts relay answers into likes and comments. Each event must really
    /// point at `target` (relays answer tag filters loosely), its signer must
    /// pass the WoT gate (web or one hop out, as podcast discovery), it must
    /// not be boost-bot output, and a like must not be a dislike ("-").
    /// Signatures are checked by the fetch before this.
    static func tally(_ events: [PodcastDiscoveryEvent], for target: AudioCommentTarget,
                      in web: WebGate.Web, now: Date = Date()) -> AudioCommentTally {
        let value = target.value, lower = target.tagName, upper = target.tagName.uppercased()
        func names(_ tagName: String, in tags: [[String]]) -> Bool {
            tags.contains { $0.count >= 2 && $0[0] == tagName && $0[1] == value }
        }
        let latest = Int64(now.timeIntervalSince1970) + maxFutureSkew

        var tally = AudioCommentTally()
        var seen = Set<String>()
        var found: [AudioComment] = []
        for e in events {
            guard seen.insert(e.id).inserted, e.createdAt <= latest else { continue }
            let subject = WebGate.Subject.note(id: e.id, author: e.pubkey, content: e.content, tags: e.tags)
            switch WebGate.judge(subject, in: web, reach: .webAndLoose) {
            case .inside, .loose: break
            case .outside, .blocked: continue
            }
            if PodcastSpamFilter.isSpam(e) { continue }
            let text = e.content.trimmingCharacters(in: .whitespacesAndNewlines)

            switch e.kind {
            case AudioCommentTarget.reactionKind, AudioCommentTarget.externalReactionKind:
                guard names(lower, in: e.tags), e.content != "-" else { continue }
                tally.likers.insert(e.pubkey.lowercased())
            case AudioCommentTarget.commentKind:
                guard names(upper, in: e.tags) || names(lower, in: e.tags), !text.isEmpty else { continue }
                // Lowercase tags name the parent: the item, or a comment.
                let parent = names(lower, in: e.tags)
                    ? nil
                    : e.tags.first { $0.count >= 2 && $0[0] == "e" }?[1]
                found.append(AudioComment(id: e.id, pubkey: e.pubkey.lowercased(), kind: e.kind,
                                          content: text, createdAt: e.createdAt, parentId: parent))
            case AudioCommentTarget.noteKind where target.readsNotes:
                guard names(lower, in: e.tags), !text.isEmpty else { continue }
                // NIP-10: the reply-marked `e`, else the last unmarked one.
                let eTags = e.tags.filter { $0.count >= 2 && $0[0] == "e" && ($0.count < 4 || $0[3] != "mention") }
                let parent = (eTags.first { $0.count >= 4 && $0[3] == "reply" } ?? eTags.last)?[1]
                found.append(AudioComment(id: e.id, pubkey: e.pubkey.lowercased(), kind: e.kind,
                                          content: text, createdAt: e.createdAt, parentId: parent))
            default:
                continue
            }
        }

        // A reply whose parent we don't have (filtered, or on a relay we
        // didn't ask) shows as a comment of its own rather than vanishing.
        let ids = Set(found.map(\.id))
        var top: [AudioComment] = []
        for c in found {
            if let parent = c.parentId, parent != c.id, ids.contains(parent) {
                tally.replies[parent, default: []].append(c)
            } else {
                top.append(c)
            }
        }
        tally.comments = Array(top.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }.prefix(maxShown))
        for key in tally.replies.keys {
            tally.replies[key]?.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }
        return tally
    }
}
