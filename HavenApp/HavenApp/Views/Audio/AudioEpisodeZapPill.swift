import SwiftUI

/// The player's zap for an episode (Audio plan B8 follow-up): pays the
/// podcaster the episode's feed names ("linked by the feed", never
/// verified), or a Nostr show's own key, and names the episode with NIP-73
/// `i`/`k`. Hidden until the feed names someone whose profile takes zaps.
struct AudioEpisodeZapPill: View {
    let podcast: PlayerPodcast
    var inset: CGFloat = 14
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var nostr = NostrService.shared

    private var podcaster: PlayerPodcaster? {
        podcast.podcaster(linkedNpub: podcast.feedURL.flatMap { feeds.feed($0)?.linkedNpub })
    }

    var body: some View {
        Group {
            if let who = podcaster {
                AudioZapPill(pubkey: who.pubkey, artist: nostr.profiles[who.pubkey]?.bestName ?? "the podcaster",
                             inset: inset, item: podcast.zapItem, linkedByFeed: who.linkedByFeed)
                    .task(id: who.pubkey) { nostr.fetchMissingProfiles(for: [who.pubkey]) }
            }
        }
        // The feed names the podcaster; the player may open before it is loaded.
        .task(id: podcast.feedURL) {
            if let url = podcast.feedURL, feeds.feed(url) == nil { await feeds.load(url, force: false) }
        }
    }
}
