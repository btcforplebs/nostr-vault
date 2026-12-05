import Foundation

/// The podcast an episode in the app's one player belongs to (Audio plan B8
/// follow-up), so the player can zap its podcaster as the episode page does.
struct PlayerPodcast: Hashable, Sendable {
    var show: PodcastShowRef
    var podcastID: PodcastID?
    /// The episode's web page, the NIP-73 hint.
    var link: String?

    init(show: PodcastShowRef, podcastID: PodcastID?, link: String?) {
        self.show = show
        self.podcastID = podcastID
        self.link = link
    }

    init(_ episode: PodcastEpisodeRef) {
        self.init(show: episode.show, podcastID: episode.podcastID, link: episode.link)
    }

    /// What the zap names: NIP-73 `i`/`k` for the episode, when it has a guid.
    var zapItem: AudioZapItem {
        AudioZapItem(target: podcastID.map { .podcast($0, hint: link) })
    }

    /// The RSS feed to read the podcaster's npub from, for a feed show.
    var feedURL: String? {
        if case .feed(let url) = show { return url }
        return nil
    }

    /// Who the player's zap pays, if anyone:
    /// - an RSS show: the npub its feed names (`linkedNpub`), checksum-checked.
    ///   Anyone can put any npub in their own feed, so it is "linked by the
    ///   feed", never verified (design §2);
    /// - a Nostr show: its first **verified** host (their own 10064/10164
    ///   lists the show). Never the show key itself: its kind 0 `lud16` is
    ///   show-signed, so a leaked show key could redirect every zap (Tron M1).
    func podcaster(linkedNpub: String?, verifiedHosts: [String] = []) -> PlayerPodcaster? {
        switch show {
        case .feed:
            guard let hex = AudioZapRecipient.podcasterHex(npub: linkedNpub) else { return nil }
            return PlayerPodcaster(pubkey: hex, linkedByFeed: true)
        case .nostr(let pubkey):
            let showKey = pubkey.lowercased()
            guard let host = verifiedHosts.map({ $0.lowercased() })
                .first(where: { $0 != showKey && $0.count == 64 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            return PlayerPodcaster(pubkey: host, linkedByFeed: false)
        }
    }
}

/// The person a podcast zap pays, and whether only the feed says so.
struct PlayerPodcaster: Hashable, Sendable {
    let pubkey: String
    let linkedByFeed: Bool
}
