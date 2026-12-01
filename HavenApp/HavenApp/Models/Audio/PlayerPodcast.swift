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
    /// - a Nostr show: the key that signs its episodes, which is the show.
    func podcaster(linkedNpub: String?) -> PlayerPodcaster? {
        switch show {
        case .feed:
            guard let hex = AudioZapRecipient.podcasterHex(npub: linkedNpub) else { return nil }
            return PlayerPodcaster(pubkey: hex, linkedByFeed: true)
        case .nostr(let pubkey):
            let key = pubkey.lowercased()
            guard key.count == 64, key.allSatisfy(\.isHexDigit) else { return nil }
            return PlayerPodcaster(pubkey: key, linkedByFeed: false)
        }
    }
}

/// The person a podcast zap pays, and whether only the feed says so.
struct PlayerPodcaster: Hashable, Sendable {
    let pubkey: String
    let linkedByFeed: Bool
}
