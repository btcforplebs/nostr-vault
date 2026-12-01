import Foundation

/// A show the Podcasts tab can open: an RSS feed, or a NIP-F4 / podstr
/// show by the key that signs its episodes.
enum PodcastShowRef: Hashable, Codable, Sendable {
    case feed(String)
    case nostr(String)

    var subscription: PodcastSubscription {
        switch self {
        case .feed(let url): return .feed(url)
        case .nostr(let pubkey): return .show(pubkey)
        }
    }

    init(_ subscription: PodcastSubscription) {
        switch subscription {
        case .feed(let url): self = .feed(url)
        case .show(let pubkey): self = .nostr(pubkey)
        }
    }
}

/// One episode as the tab shows and plays it, from an RSS item or a Nostr
/// episode event, so both kinds share the episode page and the player.
struct PodcastEpisodeRef: Hashable, Codable, Sendable, Identifiable {
    /// Stable across launches: the item guid when there is one, so the
    /// remembered place (AudioResumeStore) and the player's
    /// `.episode(guid:)` follow the episode, and an RSS episode and its
    /// Nostr twin with the same guid share one place.
    var playKey: String
    var title: String
    var showTitle: String
    var show: PodcastShowRef
    var audioURL: URL
    var artworkURL: URL?
    var duration: Int?
    var published: Date?
    var summary: String?
    /// The episode's web page, opened from the episode page.
    var link: String?
    var podcastID: PodcastID?

    var id: String { playKey }
    /// The player's id for this episode.
    var playerID: String { "podcast:" + playKey }

    init?(episode: PodcastEpisode, feed: PodcastFeed, feedURL: String) {
        guard !episode.isBlocked, let audio = episode.audioURL else { return nil }
        let guid = episode.guid.flatMap { $0.isEmpty ? nil : $0 }
        playKey = guid ?? audio.absoluteString
        title = episode.title.isEmpty ? "Untitled episode" : episode.title
        showTitle = feed.title
        show = .feed(feedURL)
        audioURL = audio
        artworkURL = (episode.imageURL ?? feed.imageURL).flatMap(Self.httpURL)
        duration = episode.duration
        published = episode.published
        summary = episode.summary.map(PodcastText.plain)
        link = episode.link
        podcastID = episode.podcastID
    }

    init?(nostr episode: NostrPodcastEpisode, show nostrShow: DiscoveredNostrShow) {
        guard let audio = Self.httpURL(episode.audioURL) else { return nil }
        let guid = episode.podcastIDs.first { if case .episode = $0 { return true } else { return false } }
        playKey = guid?.guid ?? "nostr:" + episode.eventId
        title = episode.title.isEmpty ? "Untitled episode" : episode.title
        showTitle = nostrShow.title ?? "Podcast"
        show = .nostr(nostrShow.pubkey)
        audioURL = audio
        artworkURL = (episode.imageURL ?? nostrShow.imageURL).flatMap(Self.httpURL)
        duration = episode.duration
        published = Date(timeIntervalSince1970: TimeInterval(episode.published))
        summary = episode.summary.map(PodcastText.plain)
        link = nil
        podcastID = guid
    }

    static func httpURL(_ s: String) -> URL? {
        PodcastDiscoveryIndex.httpURL(s).flatMap(URL.init(string:))
    }
}

/// Show notes arrive as HTML; the tab shows them as plain text.
enum PodcastText {
    private static let tag = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let breaks = try! NSRegularExpression(
        pattern: "<\\s*(br|/p|/div|/li|/h[1-6])\\s*/?\\s*>", options: [.caseInsensitive])
    private static let blankRuns = try! NSRegularExpression(pattern: "\\n{3,}")

    static func plain(_ html: String) -> String {
        var s = html
        s = breaks.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n")
        s = tag.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        // In order: &amp; last, so "&amp;lt;" reads as "&lt;", not "<".
        let entities = [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                        ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = blankRuns.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
