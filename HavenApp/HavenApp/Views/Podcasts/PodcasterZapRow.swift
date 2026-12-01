import SwiftUI

/// "Podcaster on Nostr" with a Zap pill (Audio plan B8). For an RSS show the
/// npub is one the feed names: anyone can put any npub in their own feed, so
/// it reads "linked by the feed" and is never shown as verified (design §2).
/// For a Nostr show the show's own key signs its episodes, so it is the show.
/// The zap names the show or episode with NIP-73 `i`/`k`.
struct PodcasterZapRow: View {
    let podcaster: Podcaster
    let item: AudioZapItem
    @ObservedObject private var nostr = NostrService.shared

    enum Podcaster: Hashable {
        /// An npub an RSS feed names.
        case linkedByFeed(npub: String)
        /// A Nostr show's own key.
        case nostrShow(pubkey: String)
    }

    /// Who the page's zap pays, if anyone.
    static func podcaster(for show: PodcastShowRef, linkedNpub: String?) -> Podcaster? {
        switch show {
        case .feed: return linkedNpub.map { .linkedByFeed(npub: $0) }
        case .nostr(let pubkey): return .nostrShow(pubkey: pubkey)
        }
    }

    private var hex: String? {
        switch podcaster {
        case .linkedByFeed(let npub): return AudioZapRecipient.podcasterHex(npub: npub)
        case .nostrShow(let pubkey): return pubkey
        }
    }

    private var caption: String {
        switch podcaster {
        case .linkedByFeed(let npub): return "Podcaster on Nostr, linked by the feed: \(npub.prefix(12))…"
        case .nostrShow: return "This show is on Nostr"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Label(caption, systemImage: "link")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let hex {
                AudioZapPill(pubkey: hex, artist: nostr.profiles[hex]?.bestName ?? "the podcaster",
                             inset: 12, item: item, linkedByFeed: isLinkedByFeed)
            }
        }
        .task(id: hex) { if let hex { nostr.fetchMissingProfiles(for: [hex]) } }
    }

    private var isLinkedByFeed: Bool {
        if case .linkedByFeed = podcaster { return true }
        return false
    }
}
