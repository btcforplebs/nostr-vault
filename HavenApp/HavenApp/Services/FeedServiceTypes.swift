import Foundation
import CoreGraphics

// MARK: - Models

/// Lightweight engagement counts per note, populated from relay data.
struct NoteStats: Equatable, Codable {
    var reactions: Int = 0
    var reposts: Int = 0
    var zaps: Int = 0
}

/// JSON result from the Go DVM's ComputePopularNotesC function.
struct PopularNoteResult: Codable {
    let id: String
    let pubkey: String
    let content: String
    let created_at: Int64
    let tags: [[String]]
    let kind: Int
    let score: Double
}

struct FeedNote: Identifiable, Hashable, Equatable, Codable {
    let id: String
    let pubkey: String
    let content: String
    let createdAt: Date
    let tags: [[String]]
    let kind: Int
    let repostedBy: String?

    static func == (lhs: FeedNote, rhs: FeedNote) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    // Cached at init to avoid recomputing on every SwiftUI render
    let isReply: Bool
    let replyToPubkey: String?
    let parentEventId: String?
    let mediaURLs: [URL]
    let linkURLs: [URL]
    let quotedEventIds: [String]

    /// The event ID of the original note referenced by a kind 6 repost (from e-tags).
    let repostedEventId: String?

    /// When the reposted note was written, from a kind 6 repost's embedded
    /// event. `createdAt` stays the repost's own time, which orders the feed.
    let originalCreatedAt: Date?

    /// `verify` checks a kind 6's embedded event (`GenericRepost.verifiedEmbedded`):
    /// only a verified one lends the row its author.
    init(id: String, pubkey: String, content: String, createdAt: Date, tags: [[String]], kind rawKind: Int, repostedBy: String? = nil,
         verify: (String) -> Bool = NostrEventVerifier.isValid(json:)) {
        // A generic repost (16) is a repost of anything but a text note.
        // Every repost rule in the app (reposter-follows membership, the
        // reposts toggle, the original fetched and drawn as its own kind)
        // is the same, so it is held as a 6 from here on.
        let kind = rawKind == GenericRepost.kind ? 6 : rawKind
        let repostedBy = rawKind == GenericRepost.kind ? (repostedBy ?? pubkey) : repostedBy
        // NIP-18: a kind 6 repost SHOULD embed the full original event as stringified JSON
        // in `content`. When present, swap to the inner author/content/tags so the UI renders
        // the reposted note directly. The outer pubkey becomes `repostedBy`.
        // Always compute `repostedEventId` from the OUTER e-tag before any swap.
        let outerRepostedEventId = kind == 6 ? GenericRepost.target(tags: tags) : nil

        var resolvedPubkey = pubkey
        var resolvedContent = content
        var resolvedTags = tags
        var resolvedRepostedBy = repostedBy
        var resolvedOriginalCreatedAt: Date?

        // An embedded event of any other kind (an article, picture, poll or
        // highlight carried by a generic repost) is not a text note: it must
        // be drawn as its own kind, so the wrapper stays bare and the row
        // fetches the original, verified, like any bare repost.
        let embedsOtherKind = kind == 6 && (GenericRepost.embeddedKind(content: content) ?? 1) != 1
        if embedsOtherKind { resolvedContent = "" }

        // The inner author is taken only from a verified event: an unsigned
        // `pubkey` in the content would put a trusted name on anyone's text
        // and pass the Web of Trust as them. Unverified, the repost stays
        // bare (its own author, tags and `e` target, empty content), so the
        // row fetches the real original by id, as for any bare repost.
        let embedsTextNote = kind == 6 && !embedsOtherKind && GenericRepost.embeddedEvent(content: content) != nil
        let verifiedInner = embedsTextNote ? GenericRepost.verifiedEmbedded(content: content, verify: verify) : nil
        if embedsTextNote && verifiedInner == nil { resolvedContent = "" }

        if let inner = verifiedInner,
           let innerContent = inner["content"] as? String,
           let innerPubkey = inner["pubkey"] as? String {
            resolvedPubkey = innerPubkey
            resolvedContent = innerContent
            if let innerTags = inner["tags"] as? [[String]] {
                resolvedTags = innerTags
            }
            if resolvedRepostedBy == nil { resolvedRepostedBy = pubkey }
            // A valid signature says nothing about the date: one outside the
            // sane range is ignored and the repost's own time stands in
            // (FeedEventTime; Int(...) on it traps in Broadcast).
            if let innerCreatedAt = (inner["created_at"] as? NSNumber)?.doubleValue {
                let date = Date(timeIntervalSince1970: innerCreatedAt)
                if FeedEventTime.isSane(date) { resolvedOriginalCreatedAt = date }
            }
        }

        self.id = id
        self.pubkey = resolvedPubkey
        self.content = resolvedContent
        self.createdAt = createdAt
        self.tags = resolvedTags
        self.kind = kind
        self.repostedBy = resolvedRepostedBy

        // Cache tag-derived properties (use resolved tags so inner imeta/reply data wins)
        let eTags = resolvedTags.filter { $0.count >= 2 && $0[0] == "e" }
        let nonMentionETags = eTags.filter { tag in
            guard tag.count >= 4 else { return true }
            return tag[3] != "mention"
        }
        // Kind 6 reposts have e-tags but are not replies
        self.isReply = kind != 6 && !nonMentionETags.isEmpty
        // The parent's author, not the first `p` (on a deep reply, the thread's starter).
        self.replyToPubkey = kind != 6 ? NIP10Thread.parentAuthor(kind: kind, tags: resolvedTags) : nil
        self.parentEventId = kind != 6 ? NIP10Thread.parentEventId(kind: kind, tags: resolvedTags) : nil

        self.repostedEventId = outerRepostedEventId
        self.originalCreatedAt = resolvedOriginalCreatedAt

        // Cache regex-derived properties (expensive — only compute once)
        let contentURLs = Self.parseMediaURLs(from: resolvedContent)
        // NIP-92 imeta tags carry URLs for uploads without file extensions
        let imetaURLs: [URL] = resolvedTags.compactMap { tag in
            guard tag.first == "imeta", tag.count >= 2 else { return nil }
            for field in tag.dropFirst() {
                if field.hasPrefix("url ") {
                    let urlStr = String(field.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                    return URL(string: urlStr).flatMap { SupportedMediaFormats.isImetaMediaURL($0) ? $0 : nil }
                }
            }
            return nil
        }
        var seen = Set<String>()
        self.mediaURLs = (contentURLs + imetaURLs).filter { seen.insert($0.absoluteString).inserted }
        self.linkURLs = Self.parseLinkURLs(from: resolvedContent, excludingMedia: self.mediaURLs)
        self.quotedEventIds = Self.quotedIds(content: resolvedContent, tags: resolvedTags, kind: kind)
        MediaHints.shared.register(tags: resolvedTags, mediaURLs: self.mediaURLs, author: resolvedPubkey)
        BlossomURIFetcher.register(self.mediaURLs, author: resolvedPubkey)
        HtreeFetcher.register(self.mediaURLs, author: resolvedPubkey)
    }

    /// Whether a row draws the reply icon for this note. Display only:
    /// `isReply` stays false for every repost, because the Replies toggle,
    /// the web gate and the profile Replies tab all count a repost as a
    /// repost. A repost that embeds a reply still says it is one. A bare
    /// repost carries only its own `e`/`p` target, so it shows nothing here;
    /// the row asks the fetched original instead (see `replyMarkerSource`).
    var showsReplyMarker: Bool {
        guard kind == 6 else { return isReply }
        guard !content.isEmpty else { return false }
        return tags.contains { tag in
            tag.count >= 2 && tag[0] == "e" && (tag.count < 4 || tag[3] != "mention")
        }
    }

    /// Who the reply icon names: the parent's author, for a reply and for a
    /// repost that embeds one. Display only, like `showsReplyMarker`.
    var shownReplyToPubkey: String? {
        guard kind == 6 else { return replyToPubkey }
        guard showsReplyMarker else { return nil }
        return NIP10Thread.parentAuthor(kind: 1, tags: tags)
    }

    /// The note whose reply marker a row shows: for an empty-content repost
    /// the original it carries once found, everywhere else the note itself.
    static func replyMarkerSource(for note: FeedNote, original: FeedNote?) -> FeedNote {
        if note.kind == 6 && note.content.isEmpty, let original { return original }
        return note
    }

    var replyCount: Int {
        tags.filter { $0.count >= 2 && $0[0] == "e" }.count
    }

    var note1: String {
        guard let data = Bech32.hexToData(id) else { return id }
        return Bech32.encode(hrp: "note", data: data) ?? id
    }

    var nevent: String {
        Bech32.encodeNevent(idHex: id, pubkeyHex: pubkey, kind: kind) ?? note1
    }

    // MARK: - Static parsers (called once at init)

    private static func parseMediaURLs(from content: String) -> [URL] {
        SupportedMediaFormats.mediaURLs(in: content)
    }

    /// The posts framed under the text. A highlight's source rides the quote
    /// path too: fetched, drawn and opened like a quoted note.
    private static func quotedIds(content: String, tags: [[String]], kind: Int) -> [String] {
        QuoteReference.resolvedIdentifiers(in: content)
            + [kind == highlightKind ? FeedHighlight.sourceReference(tags: tags) : nil].compactMap { $0 }
    }

    /// Extracts non-media HTTP(S) URLs from content for link preview cards.
    private static func parseLinkURLs(from content: String, excludingMedia mediaURLs: [URL]) -> [URL] {
        let regex = NoteURLs.cardRegex
        let ns = content as NSString
        let range = NSRange(location: 0, length: ns.length)
        let mediaSet = Set(mediaURLs.map { $0.absoluteString })

        var seen = Set<String>()
        return regex.matches(in: content, range: range)
            .compactMap { URL(string: ns.substring(with: $0.range)) }
            .filter { !mediaSet.contains($0.absoluteString) }
            .filter { seen.insert($0.absoluteString).inserted }
    }

    // MARK: - Codable (encodes resolved properties to avoid NIP-18 double-resolution on decode)

    enum CodingKeys: String, CodingKey {
        case id, pubkey, content, createdAt, tags, kind, repostedBy
        case isReply, replyToPubkey, parentEventId, mediaURLs, linkURLs, quotedEventIds, repostedEventId
        case originalCreatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.pubkey = try c.decode(String.self, forKey: .pubkey)
        self.content = try c.decode(String.self, forKey: .content)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.tags = try c.decode([[String]].self, forKey: .tags)
        self.kind = try c.decode(Int.self, forKey: .kind)
        self.repostedBy = try c.decodeIfPresent(String.self, forKey: .repostedBy)
        self.isReply = try c.decode(Bool.self, forKey: .isReply)
        self.replyToPubkey = try c.decodeIfPresent(String.self, forKey: .replyToPubkey)
        self.parentEventId = try c.decodeIfPresent(String.self, forKey: .parentEventId)
        // Saved before the media/web-page rule: drop what it now rejects, or
        // cached notes keep their njump.me "image" tiles. The dropped links go
        // back to the link cards they were kept out of.
        let savedMedia = try c.decode([URL].self, forKey: .mediaURLs)
        let imetaStrings = Set(tags.compactMap { tag -> String? in
            guard tag.first == "imeta" else { return nil }
            return tag.dropFirst().first { $0.hasPrefix("url ") }
                .map { String($0.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        })
        self.mediaURLs = savedMedia.filter { url in
            imetaStrings.contains(url.absoluteString)
                ? SupportedMediaFormats.isImetaMediaURL(url)
                : SupportedMediaFormats.isMediaURL(url)
        }
        let savedLinks = try c.decodeIfPresent([URL].self, forKey: .linkURLs) ?? []
        self.linkURLs = mediaURLs.count == savedMedia.count
            ? savedLinks
            : Self.parseLinkURLs(from: content, excludingMedia: mediaURLs)
        // Saved by a build that framed a post named without `nostr:` too: read
        // the text again, or the frame stays beside the link.
        let savedQuotes = try c.decode([String].self, forKey: .quotedEventIds)
        self.quotedEventIds = savedQuotes.isEmpty ? [] : Self.quotedIds(content: content, tags: tags, kind: kind)
        self.repostedEventId = try c.decodeIfPresent(String.self, forKey: .repostedEventId)
        // Saved by a build that kept any inner date: drop one out of range.
        self.originalCreatedAt = try c.decodeIfPresent(Date.self, forKey: .originalCreatedAt)
            .flatMap { FeedEventTime.isSane($0) ? $0 : nil }
        MediaHints.shared.register(tags: tags, mediaURLs: mediaURLs, author: pubkey)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(pubkey, forKey: .pubkey)
        try c.encode(content, forKey: .content)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(tags, forKey: .tags)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(repostedBy, forKey: .repostedBy)
        try c.encode(isReply, forKey: .isReply)
        try c.encodeIfPresent(replyToPubkey, forKey: .replyToPubkey)
        try c.encodeIfPresent(parentEventId, forKey: .parentEventId)
        try c.encode(mediaURLs, forKey: .mediaURLs)
        try c.encode(linkURLs, forKey: .linkURLs)
        try c.encode(quotedEventIds, forKey: .quotedEventIds)
        try c.encodeIfPresent(repostedEventId, forKey: .repostedEventId)
        try c.encodeIfPresent(originalCreatedAt, forKey: .originalCreatedAt)
    }

    /// Technical heuristic to filter out spam, bots, empty, duplicate, or telemetry noise.
    static func isNoiseOrSpam(content: String, tags: [[String]]) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        
        // 1. JSON / technical payloads (common in spam/telemetry)
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return true
        }
        
        let lower = trimmed.lowercased()
        if lower.contains("nostr-wallet-connect") ||
           lower.contains("\"method\":") ||
           lower.contains("\"result\":") ||
           lower.contains("nip47") {
            return true
        }
        
        // 2. Excessive consecutive repeated characters (e.g. spam lines or emoji flood)
        var consecutiveCount = 1
        var lastChar: Character? = nil
        for char in trimmed {
            if let last = lastChar, last == char {
                consecutiveCount += 1
                if consecutiveCount >= 20 {
                    return true
                }
            } else {
                consecutiveCount = 1
            }
            lastChar = char
        }
        
        // 3. Hashtag or Mention stuffing (in very short content). Skip the mention
        // half of this check for replies: NIP-10 has them correctly carry a p-tag
        // for every thread participant (so everyone gets notified), which easily
        // exceeds this threshold in a busy thread — that's normal protocol
        // structure, not spam, and hiding it made people's own replies vanish
        // from thread views.
        let hashtags = tags.filter { $0.count >= 2 && $0[0] == "t" }
        let eTags = tags.filter { $0.count >= 2 && $0[0] == "e" }
        let isReply = eTags.contains { tag in
            guard tag.count >= 4 else { return true }
            return tag[3] != "mention"
        }
        let mentions = tags.filter { $0.count >= 2 && $0[0] == "p" }
        if trimmed.count < 100 {
            if hashtags.count > 6 || (!isReply && mentions.count > 6) {
                return true
            }
        }
        
        // 4. Common bot status updates, advertising, or phishing
        let spamKeywords = [
            "relay status:", "relay uptime:", "ping time:", "block height:",
            "free bitcoin", "earn double bitcoin", "telegram channel for free",
            "pump telegram", "whatsapp group", "click here to claim"
        ]
        for keyword in spamKeywords {
            if lower.contains(keyword) {
                return true
            }
        }
        
        return false
    }
}

// MARK: - Thread grouping

/// `FeedNote` already carries everything the thread grouper needs; this just
/// names `pubkey` the way the protocol does, so the grouping logic can be unit
/// tested against a plain fixture instead of a live note.
extension FeedNote: ThreadGroupable {
    var authorPubkey: String { pubkey }
}

// MARK: - BackgroundAccumulator

/// Thread-safe buffer for events parsed off the main thread.
/// All methods must be called on the FeedService processingQueue.
final class BackgroundAccumulator: @unchecked Sendable {
    /// The feed's current subscription generation, read on processingQueue
    /// to drop frames for an earlier one (FeedSpeedPolicy.isStaleFeedSub).
    /// Changed only by `beginGeneration`.
    private(set) var feedSubGeneration = 0
    var notes: [FeedNote] = []
    var profiles: [String] = []
    /// Reaction events. Used for both self-like detection and per-note
    /// reaction counting.
    var reactionEvents: [EngagementTracker.ReactionEvent] = []
    /// Note IDs that were reposted (from kind 6 events).
    var repostTargets: [String] = []
    /// Raw event JSON strings for NIP-18 repost embedding (id → stringified JSON with sig).
    var rawEventEntries: [(id: String, json: String)] = []
    var flushScheduled = false

    /// Dedup set for engagement events (reactions, etc.) to avoid double-counting
    /// from multiple relays. NOT drained — persists across flushes.
    var seenEngagementIds = Set<String>()
    private static let maxEngagementIds = 20_000

    /// When each lookup response id was last verified. Every relay asked
    /// answers with the same note; only the first valid copy is worth a
    /// signature check. Entries lapse after a few seconds so a later re-fetch of the
    /// same note (after a cache trim or feed switch) is verified again.
    private var parentFetchClaims: [String: Date] = [:]
    private static let parentFetchClaimWindow: TimeInterval = 10

    /// True if a copy of `id` already passed verification within the window.
    func parentFetchRecentlyVerified(_ id: String, now: Date = Date()) -> Bool {
        guard let at = parentFetchClaims[id] else { return false }
        return now.timeIntervalSince(at) < Self.parentFetchClaimWindow
    }

    /// Record that a copy of `id` passed verification. Only valid copies are
    /// recorded, so a relay answering first with a forgery cannot shadow the
    /// genuine note.
    func markParentFetchVerified(_ id: String, now: Date = Date()) {
        if parentFetchClaims.count > 2_000 {
            parentFetchClaims = parentFetchClaims.filter {
                now.timeIntervalSince($0.value) < Self.parentFetchClaimWindow
            }
        }
        parentFetchClaims[id] = now
    }

    func forgetParentFetch(_ id: String) { parentFetchClaims[id] = nil }

    func resetParentFetchClaims() { parentFetchClaims.removeAll() }

    static let flushIntervalFast: TimeInterval = 0.2
    static let flushIntervalNormal: TimeInterval = 0.5
    static let flushIntervalRealtime: TimeInterval = 0.05

    /// During initial feed load, flush more frequently so content appears sooner.
    /// Set to true by FeedService when subscribeToAllRelays starts; false on EOSE.
    var isInitialLoad = false

    /// Global feed mode uses ultra-fast flushing for real-time streaming.
    /// Set to true when feedMode is .global or media+global.
    var isGlobalMode = false

    var effectiveFlushInterval: TimeInterval {
        if isGlobalMode { return Self.flushIntervalRealtime }
        return isInitialLoad ? Self.flushIntervalFast : Self.flushIntervalNormal
    }

    /// The feed on screen changed (tab or account switch, factory reset): the
    /// posts waiting here were parsed for the old one, so they go. The new
    /// feed asks its relays again and gets any it shares.
    ///
    /// Reaction and repost counts stay. They hold for a note whoever is
    /// reading, and `seenEngagementIds` would refuse them if sent again.
    func beginGeneration(_ generation: Int) {
        guard generation != feedSubGeneration else { return }
        feedSubGeneration = generation
        notes.removeAll()
        profiles.removeAll()
        rawEventEntries.removeAll()
    }

    /// Adds a post parsed while `generation` was current. Adding is its own
    /// step on processingQueue, so a switch can come between the two: the
    /// post is then the old feed's and is dropped.
    func addPost(_ note: FeedNote, sender: String, rawEntries: [(id: String, json: String)], generation: Int) {
        guard generation == feedSubGeneration else { return }
        notes.append(note)
        profiles.append(sender)
        rawEventEntries.append(contentsOf: rawEntries)
        // After FeedNote.init swaps for kind 6 reposts, note.pubkey is the original author.
        // Fetch their profile too so the reposted card renders with the right name/avatar.
        if note.pubkey != sender { profiles.append(note.pubkey) }
    }

    struct Snapshot {
        /// The feed generation the posts belong to.
        let generation: Int
        let notes: [FeedNote]
        let profiles: [String]
        let reactionEvents: [EngagementTracker.ReactionEvent]
        let repostTargets: [String]
        let rawEventEntries: [(id: String, json: String)]

        /// What main may apply once `current` is the feed's generation: all of
        /// it, or only the engagement counts when the feed changed while this
        /// was on its way (see `beginGeneration`).
        func applicable(to current: Int) -> Snapshot {
            guard generation != current else { return self }
            return Snapshot(generation: generation, notes: [], profiles: [], reactionEvents: reactionEvents,
                            repostTargets: repostTargets, rawEventEntries: [])
        }
    }

    func drain() -> Snapshot {
        // Take, don't removeAll(keepingCapacity:): the snapshot shares the
        // storage, so keeping capacity allocated a new burst-sized buffer on
        // every flush (BufferTake).
        let snap = Snapshot(
            generation: feedSubGeneration,
            notes: BufferTake.take(&notes),
            profiles: BufferTake.take(&profiles),
            reactionEvents: BufferTake.take(&reactionEvents),
            repostTargets: BufferTake.take(&repostTargets),
            rawEventEntries: BufferTake.take(&rawEventEntries)
        )
        flushScheduled = false

        // Cap dedup set to prevent unbounded growth. Evict roughly half rather
        // than clearing entirely so recent IDs still suppress duplicates.
        // Sort before evicting so every device drops the same (lexicographically smallest) IDs.
        if seenEngagementIds.count > Self.maxEngagementIds {
            let keepCount = Self.maxEngagementIds / 2
            let sorted = seenEngagementIds.sorted(by: >)
            seenEngagementIds = Set(sorted.prefix(keepCount))
        }
        return snap
    }
}

// MARK: - FeedService

enum MediaFeedMode: String, CaseIterable {
    case following = "Following"
    case global = "Global"
}

/// Filter for the Popular feed: show all, only follows, or only non-follows.
enum PopularFilter: String, CaseIterable {
    case all = "All"
    case follows = "Follows"
    case nonFollows = "Non-Follows"
}

/// Feed mode: following (contacts only), discovery (extended network), global (all notes), popular (trending), media grid, or articles (long-form from follows).
enum FeedMode: String, CaseIterable {
    case following = "Following"
    case discovery = "Discovery"
    case global = "Global"
    case hashtags = "Hashtags"
    case popular = "Popular"
    case groups = "Groups"
    case catchUp = "Catch Up"
    case underrated = "Underrated"
    case media = "Media"
    // Relays before diVines, as on web and Android: the default order only;
    // a saved custom order is kept (FeedMenuOrder).
    case relays = "Relays"
    case reels = "Reels"
    case articles = "Articles"
    case recipes = "Recipes"
    case marketplace = "Marketplace"
    case live = "Live"
    case polls = "Polls"
    case music = "Music"
}

extension FeedMode {
    /// The local DVM computes this feed (Popular, Catch Up, Underrated): no
    /// relay subscription, no paging, a fixed ordered set (LocalDvmFeed).
    var localDvm: LocalDvmFeed? { LocalDvmFeed(rawValue: rawValue) }
    var isLocalDvm: Bool { localDvm != nil }
}

extension FeedMode {
    /// Name shown in the feed picker and the top bar.
    var displayName: String {
        switch self {
        case .discovery: return "Discover"
        case .reels: return "diVines"
        // Raw value stays "Music" so saved feed choices still load.
        case .music: return "Audio"
        default: return rawValue
        }
    }

    /// Icon for the feed picker and the top bar. Popular, Articles, Recipes
    /// and Live match their empty-state icons.
    var symbolName: String {
        switch self {
        case .following: return "person.2"
        case .discovery: return "sparkles"
        case .global: return "globe"
        case .hashtags: return "number"
        case .popular: return "flame"
        case .groups: return "person.3"
        case .catchUp: return "clock.arrow.circlepath"
        case .underrated: return "binoculars"
        case .media: return "photo.on.rectangle"
        case .reels: return "play.rectangle"
        case .relays: return "antenna.radiowaves.left.and.right"
        case .articles: return "doc.richtext"
        case .recipes: return "fork.knife"
        case .marketplace: return "bag"
        case .live: return "dot.radiowaves.left.and.right"
        case .polls: return "chart.bar.xaxis"
        case .music: return "music.note"
        }
    }
}

extension FeedMode {
    /// The reader's feed picker: order of every entry (feeds and By person,
    /// see `FeedMenuEntry`), as comma-separated raw values (`FeedMenuOrder`).
    /// The starred entries are under `FeedMenuEntry.starredKey`;
    /// `menuStarredKey` is the starred list saved before By person could be
    /// starred, and `menuHiddenKey` the older show/hide list. Both are read
    /// only to carry a reader's edited picker over once.
    static let menuOrderKey = "feedMenu.order"
    static let menuHiddenKey = "feedMenu.hidden"
    static let menuStarredKey = "feedMenu.starred"
}

/// Per-account, in-memory snapshot of the feed state. Captured before switching
/// accounts and restored on switch-back so the feed reappears instantly instead
/// of going through a full cold reload. Engagement state (likes/zaps) is also
/// scoped here so it doesn't leak across accounts.
struct AccountFeedSnapshot {
    var notes: [FeedNote] = []
    var parentNotesCache: [String: FeedNote] = [:]
    var followedPubkeys: [String] = []
    var extendedNetworkPubkeys: [String] = []
    var noteStats: [String: NoteStats] = [:]
    var likedEventIds: Set<String> = []
    var zappedEventIds: [String: Int] = [:]
    var contactListContent: String = ""
    var contactListPTags: [[String]] = []
    var lastFetchedContactCount: Int = 0
    var hasAttemptedContactLoad: Bool = false
    var capturedAt: Date = Date()
    /// The feed's own last-post time when this was taken.
    var liveEventTimestamp: Int64
    /// The feed the notes came from (`feedId`).
    var feed: String

    /// Seen is exactly what was saved. A post left out can then come back from
    /// relays instead of being refused as already seen.
    var seenIds: Set<String> { Set(notes.map(\.id)) }

    /// The newest notes of a feed with none waiting, and room for as many
    /// again (`FeedService.maxPendingNotes`) when some are.
    static let maxFeedNotes = 200
    static let maxNotes = 400

    /// What a snapshot keeps of a feed: its newest notes, counting the posts
    /// still `waiting` (behind the "New Posts" pill, or not merged in yet). All
    /// of `notes` is merged before the cut: a waiting post older than the notes
    /// kept would leave a gap that scrolling down never fills. A feed with none
    /// waiting keeps its own order: Popular's is a ranking.
    static func notesToSave(_ notes: [FeedNote], waiting: [FeedNote]) -> [FeedNote] {
        guard !waiting.isEmpty else { return Array(notes.prefix(maxFeedNotes)) }
        var kept = Set<String>()
        let saved = (waiting + notes).filter { kept.insert($0.id).inserted }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id }
        return Array(saved.prefix(maxNotes))
    }

    /// The last-post time to save for the feed on screen. Popular, Catch Up and
    /// Underrated are computed: opened from its own saved copy, one carries that
    /// copy's newest post, a time relays were never asked up to. Saved as 0, so
    /// a feed restored from this asks for its full first window. The same goes
    /// for a load not finished yet, from the time it began at: the first post to
    /// arrive moves the feed's own time to now, past everything still to come.
    static func liveTimestamp(of mode: FeedMode, lastEvent: Int64, unfinishedSince: Int64?) -> Int64 {
        mode.isLocalDvm ? 0 : unfinishedSince ?? lastEvent
    }

    /// The newest saved post, or the feed's own (`live`) time when that is
    /// lower. 0 stays 0: the notes came without relays being asked (Popular
    /// is computed), so the next feed must ask for its full first window.
    static func resumeTimestamp(_ notes: [FeedNote], live: Int64) -> Int64 {
        min(live, notes.map { FeedEventTime.seconds($0.createdAt) }.max() ?? 0)
    }

    /// Where relays are asked from when a snapshot is put on screen. Its time
    /// only holds for the feed it came from (`savedFrom`): Global's newest post
    /// is seconds old, and Following resumed from there never asked for what
    /// your follows posted before it. Any other feed, or one not known (a file
    /// from an earlier build), asks for its full first window.
    static func resumeTimestamp(_ notes: [FeedNote], live: Int64, savedFrom: String?, opening: String) -> Int64 {
        savedFrom == opening ? resumeTimestamp(notes, live: live) : 0
    }

    /// Names a feed in a snapshot. Media, Articles and Polls each hold two
    /// feeds, Following and Global.
    static func feedId(_ mode: FeedMode, media: MediaFeedMode, articles: MediaFeedMode, polls: MediaFeedMode) -> String {
        switch mode {
        case .media: return "\(mode.rawValue)|\(media.rawValue)"
        case .articles: return "\(mode.rawValue)|\(articles.rawValue)"
        case .polls: return "\(mode.rawValue)|\(polls.rawValue)"
        default: return mode.rawValue
        }
    }
}

/// Lightweight, Codable subset of AccountFeedSnapshot persisted to disk so that
/// switching to a previously-visited account after app restart doesn't require a
/// full cold load. Excludes parentNotesCache (large, re-fetched lazily), seenIds
/// (rebuilt from notes), and interaction state (already persisted separately).
struct DiskFeedSnapshot: Codable {
    var notes: [FeedNote]
    var followedPubkeys: [String]
    var extendedNetworkPubkeys: [String]
    var noteStats: [String: NoteStats]
    var contactListContent: String
    var contactListPTags: [[String]]
    var lastFetchedContactCount: Int
    var capturedAt: Date
    /// Where relays are asked from again. Files from builds that left out the
    /// waiting posts carry a time past them, so restoring passes this through
    /// `AccountFeedSnapshot.resumeTimestamp`. Older builds need it to decode.
    var lastEventTimestamp: Int64 = 0
    /// `created_at` of the contact list last published/committed locally.
    /// Optional so existing snapshots (written before this field) still decode.
    var ownContactListCreatedAt: Int64?
    /// The feed the notes came from (`AccountFeedSnapshot.feedId`). Optional:
    /// files from builds before this field have none.
    var feed: String?

    /// Snapshots older than 7 days are considered stale.
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
}

/// Emitted when notes that other rows *reference* (thread parents, kind-6
/// originals, quoted notes) arrive from a relay and land in
/// `FeedService.parentNotesCache`. The feed's row-data cache is keyed by the
/// referencing note's id, so an arriving reference changes no row's own id and
/// no other published property — without this signal the row keeps rendering
/// its skeleton until something unrelated (a new note, a profile, a like)
/// happens to force a re-resolve.
///
/// `generation` makes two consecutive batches with identical ids distinct, so
/// `onChange` still fires.
struct ReferencedNoteSignal: Equatable {
    var generation: Int = 0
    var ids: Set<String> = []
}

extension FeedNote: ReferencedNoteRow {
    /// NIP-10 root marker. nil for a root note and for a legacy reply that
    /// carries no marked `e` tag — in both cases the parent edge is enough.
    var threadRootEventId: String? {
        tags.first { $0.count >= 4 && $0[0] == "e" && $0[3] == "root" }?[1]
    }
}

extension FeedNote {
    /// NIP-68 picture post.
    static let pictureKind = 20
    /// NIP-84 highlight: a passage someone marked in an article or page.
    static let highlightKind = 9802

    /// Every kind the timelines (Following, Discovery, Global, Popular)
    /// ask for and draw as a card. The relay's feed cache holds the same set
    /// (`haven-go/feedsync.go` `feedKinds`).
    static let timelineKinds = [1, 6, 30023, NIP10Thread.commentKind, NIP88Poll.kind,
                                GenericRepost.kind, pictureKind, highlightKind]

    /// The feed's spam check for an event of `kind`. Long-form posts are
    /// markdown: blank-line runs, `-----` rules and `.....` leaders are normal
    /// there, and the repeated-character rule threw real articles away (an
    /// article with 25 blank lines in a row, 2026-11-11).
    static func isFeedNoise(kind: Int, content: String, tags: [[String]]) -> Bool {
        if longFormKinds.contains(kind) { return false }
        return isNoiseOrSpam(content: content, tags: tags)
    }

    /// NIP-23 long-form article and its draft.
    static let longFormKinds: Set<Int> = [30023, 30024]
}
