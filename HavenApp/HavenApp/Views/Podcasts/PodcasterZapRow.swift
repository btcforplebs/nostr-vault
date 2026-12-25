import SwiftUI

/// "Podcaster on Nostr" with a Zap pill (Audio plan B8), on a show's and an
/// episode's page. Who it pays is `PlayerPodcast.podcaster`, the same rule as
/// the player: for an RSS show the npub its feed names, "linked by the feed"
/// and never shown as verified (design §2); for a Nostr show its verified
/// host, never the show's own key (Tron M1). No one to pay: no row.
/// The zap names the show or episode with NIP-73 `i`/`k`.
struct PodcasterZapRow: View {
    let podcast: PlayerPodcast
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared

    private var linkedNpub: String? { podcast.feedURL.flatMap { feeds.feed($0)?.linkedNpub } }

    private var showKey: String? {
        if case .nostr(let key) = podcast.show { return key }
        return nil
    }

    private var podcaster: PlayerPodcaster? {
        podcast.podcaster(linkedNpub: linkedNpub, verifiedHosts: showKey.flatMap { shows.show($0)?.hosts } ?? [])
    }

    private var caption: String {
        if let linkedNpub { return "Podcaster on Nostr, linked by the feed: \(linkedNpub.prefix(12))…" }
        return "This show's host is on Nostr"
    }

    var body: some View {
        if let who = podcaster {
            HStack(spacing: 10) {
                Label(caption, systemImage: "link")
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                AudioZapPill(pubkey: who.pubkey, artist: nostr.profiles[who.pubkey]?.bestName ?? "the podcaster",
                             inset: 12, item: podcast.zapItem, linkedByFeed: who.linkedByFeed)
            }
            .task(id: who.pubkey) { nostr.fetchMissingProfiles(for: [who.pubkey]) }
        }
    }
}
