import Foundation

/// What `PodcastDiscoveryIndex` reads: the fields of a Nostr event it needs,
/// so the pure logic compiles without the app's relay code. The service
/// builds these from signature-checked `NostrEvent`s.
struct PodcastDiscoveryEvent: Hashable, Sendable {
    var id: String
    var pubkey: String
    var createdAt: Int64
    var kind: Int
    var tags: [[String]]
    var content: String

    func firstTag(_ name: String) -> [String]? {
        tags.first { $0.count >= 2 && $0[0] == name && !$0[1].isEmpty }
    }

    func value(_ name: String) -> String? { firstTag(name)?[1] }
}

/// The kinds discovery reads (design §6, §11 B5).
enum PodcastDiscoveryKind {
    /// Fountain-style notes on an episode or show (NIP-73 `i` tags).
    static let note = 1
    /// NIP-F4 episode, signed by the show's own key.
    static let nativeEpisode = 54
    /// NIP-51 favorite podcasts: `url` (RSS) and `p` (NIP-F4 show) items.
    static let favorites = 10054
    /// NIP-F4 show metadata, signed by the show's own key.
    static let nativeShow = 10154
    /// podstr episode. Other apps reuse 30054 (xray writes assessments
    /// there), so only an event with an `audio` tag counts.
    static let podstrEpisode = 30054

    /// The owner's list of shows it hosts (`p` = show key), signed by the
    /// owner. F4's example says 10064, its prose 10164 (nips PR 2535): both.
    static let authoredPodcasts = [10064, 10164]

    static let lists = [favorites, nativeShow, nativeEpisode, podstrEpisode]
}

/// Why a person counts toward a row.
enum PodcastDiscoveryRing: Int, Comparable, Codable, Sendable {
    /// Hop 2: one hop past your web, rationed (`WebGate.Verdict.loose`).
    case circle = 0
    /// Your web: you, your follows, vouched hop 2 (`.inside`).
    case web = 1

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// People behind a row, newest first, each once, with the best ring.
struct PodcastDiscoveryPeople: Hashable, Codable, Sendable {
    private(set) var pubkeys: [String] = []
    private(set) var ring: PodcastDiscoveryRing = .circle
    private(set) var latest: Int64 = 0

    var count: Int { pubkeys.count }

    mutating func add(_ pubkey: String, ring r: PodcastDiscoveryRing, at time: Int64) {
        let key = pubkey.lowercased()
        if !pubkeys.contains(key) { pubkeys.append(key) }
        if pubkeys.count == 1 || r > ring { ring = r }
        latest = max(latest, time)
    }
}

/// An RSS feed someone listed (kind 10054 `url`) or linked (an `r` tag or a
/// link in a note). B6 fetches and parses it with `PodcastFeedParser`; until
/// then it is only a URL people pointed at.
struct DiscoveredPodcastFeed: Hashable, Codable, Sendable, Identifiable {
    enum Source: String, Codable, Sendable { case favorites, link }
    var url: String
    var sources: Set<Source> = []
    var people = PodcastDiscoveryPeople()
    var id: String { url }
}

/// A NIP-F4 show (its own key) or a podstr author's episodes.
struct DiscoveredNostrShow: Hashable, Codable, Sendable, Identifiable {
    /// The key that signs the episodes.
    var pubkey: String
    var title: String?
    var summary: String?
    var imageURL: String?
    var website: String?
    /// The 10154's NIP-73 `podcast:guid`, kept on edit.
    var guid: String?
    /// Hosts named by the show's 10154 `p` tags whose own 10064/10164
    /// lists the show (`PodcastHostClaims`). Only these count for the WoT
    /// gate, the people shelf and search.
    var hosts: [String] = []
    /// Hosts the show names that haven't listed it back: "claims host".
    var claimedHosts: [String] = []
    /// Who signed episodes here or listed the show in a 10054 `p` item.
    var people = PodcastDiscoveryPeople()
    var episodes: [NostrPodcastEpisode] = []
    var id: String { pubkey }
}

/// One episode whose audio is on Nostr (kind 54 or podstr 30054).
struct NostrPodcastEpisode: Hashable, Codable, Sendable, Identifiable {
    var eventId: String
    var kind: Int
    var pubkey: String
    var title: String
    var summary: String?
    var audioURL: String
    var mimeType: String?
    var byteSize: Int64?
    var duration: Int?
    var published: Int64
    var imageURL: String?
    /// NIP-73 IDs the episode carries, so comments on its RSS twin match.
    var podcastIDs: [PodcastID] = []
    /// podstr's `d` tag, for the 30054 address.
    var dTag: String?
    var id: String { eventId }
}

/// A show or episode people talked about with NIP-73 tags (Fountain-style
/// kind 1). Usually no audio and no RSS link (design §6): the row shows who
/// mentioned it, links out through `hint`, and gets comments and zaps later.
struct PodcastMention: Hashable, Codable, Sendable, Identifiable {
    var podcastID: PodcastID
    /// The show's ID when the note named it next to the episode.
    var showID: PodcastID?
    /// A web page for it, from the `i` tag (usually fountain.fm).
    var hint: String?
    var people = PodcastDiscoveryPeople()
    var noteIds: [String] = []
    var id: String { podcastID.value }
}

/// Everything discovery found, sorted for display: rows from your web
/// before circle rows, then by how many people, then newest.
struct PodcastDiscoveryResult: Hashable, Codable, Sendable {
    var feeds: [DiscoveredPodcastFeed] = []
    var shows: [DiscoveredNostrShow] = []
    var mentions: [PodcastMention] = []
    /// Episodes and shows your follows boosted (`PodcastBoosts`), not
    /// stored: rebuilt from what was fetched.
    var boosts: [PodcastBoost] = []

    var isEmpty: Bool { feeds.isEmpty && shows.isEmpty && mentions.isEmpty }
}
