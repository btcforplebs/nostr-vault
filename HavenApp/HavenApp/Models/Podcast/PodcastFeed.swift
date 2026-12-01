import Foundation

/// One show, read on the device from the show's own RSS feed (B4 of the
/// Audio plan, RESEARCH/NV_PODCASTS_RSS_DESIGN_2026_11_20.md §11). No
/// directory and no proxy: the app fetches the one feed the user opens and
/// `PodcastFeedParser` turns it into this.
struct PodcastFeed: Hashable, Codable, Sendable {
    /// Where the feed was fetched from, when known.
    var feedURL: String?
    var title: String
    var author: String?
    var summary: String?
    /// The show's web page (`<link>`).
    var link: String?
    var imageURL: String?
    var language: String?
    /// `<podcast:medium>`: "podcast", "music", "audiobook" and so on.
    var medium: String?
    /// `<podcast:license>`, shown where a feed has one.
    var license: String?
    /// The feed's own `<podcast:guid>`, when it carries one.
    var declaredGUID: String?
    /// `<itunes:block>yes` or an unbounded `<podcast:block>yes`: the
    /// publisher asked apps not to list the show. We have no service slug,
    /// so a slugged `<podcast:block id=…>` never applies to us.
    var isBlocked: Bool = false
    /// `<podcast:value>` recipients, only to *display* who gets paid. No
    /// keysend or streaming sats (Logen 2026-11-20, call 3).
    var valueRecipients: [PodcastValueRecipient] = []
    /// An npub the feed itself names (see `PodcastNostrLink`). A claim by
    /// the feed, never shown as verified.
    var linkedNpub: String?
    var episodes: [PodcastEpisode] = []

    /// The show's GUID: the declared one, else the namespace's UUIDv5 of the
    /// feed URL. Nil when neither is known.
    var guid: String? {
        if let declaredGUID, !declaredGUID.isEmpty { return declaredGUID }
        guard let feedURL, !feedURL.isEmpty else { return nil }
        return PodcastID.feedGUID(forFeedURL: feedURL)
    }

    /// The show's NIP-73 ID, when it has a GUID.
    var id: PodcastID? { guid.map(PodcastID.show) }

    /// Episodes a listener can open: with an http(s) enclosure and not
    /// blocked one by one. Newest first when dates are known.
    var playableEpisodes: [PodcastEpisode] {
        episodes
            .filter { !$0.isBlocked && $0.audioURL != nil }
            .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }
}

/// One `<item>` of a feed.
struct PodcastEpisode: Hashable, Codable, Sendable, Identifiable {
    var title: String
    /// The item's `<guid>`: the NIP-73 episode GUID. Opaque, compared exactly.
    var guid: String?
    var enclosureURL: String?
    var enclosureType: String?
    /// Bytes, from `<enclosure length>`. Feeds often send 0; that means unknown.
    var enclosureLength: Int64?
    var published: Date?
    /// Seconds, from `<itunes:duration>`.
    var duration: Int?
    var summary: String?
    var link: String?
    var imageURL: String?
    var season: Int?
    var episodeNumber: Int?
    var chaptersURL: String?
    var transcriptURL: String?
    /// `<itunes:block>yes` on the item.
    var isBlocked: Bool = false

    /// The episode's NIP-73 ID. An episode with no `<guid>` can play but has
    /// no comments, likes or zaps (it has nothing to point at).
    var podcastID: PodcastID? {
        guard let guid, !guid.isEmpty else { return nil }
        return .episode(guid)
    }

    var audioURL: URL? {
        guard let s = enclosureURL, let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    var id: String { guid ?? enclosureURL ?? title }
}

/// One `<podcast:valueRecipient>`.
struct PodcastValueRecipient: Hashable, Codable, Sendable {
    var name: String?
    /// "node" (keysend pubkey) or "lnaddress".
    var type: String
    var address: String
    var split: Int
    /// `fee="true"`: comes off the top before the splits.
    var isFee: Bool = false
}
