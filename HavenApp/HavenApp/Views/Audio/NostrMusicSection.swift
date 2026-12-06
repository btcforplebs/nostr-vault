import Combine
import SwiftUI

/// "From your follows" at the top of the Music tab (Audio plan B3): songs
/// the people you follow posted on Nostr. Shows the newest few, with the
/// rest a tap away; hidden while there are none. Who is listening now
/// comes first, their playlists after.
struct NostrMusicSection: View {
    @ObservedObject private var source = NostrMusicSource.shared
    /// Not FeedService itself: observing it would redraw this on every feed change.
    @State private var followCount = FeedService.shared.followedPubkeys.count
    @State private var showsAll = false

    static let shortCount = 8

    var body: some View {
        Group {
            NostrListeningNowRow()
            if !source.tracks.isEmpty {
                let shown = showsAll ? source.tracks : Array(source.tracks.prefix(Self.shortCount))
                MusicSectionHeader(title: "From your follows") {
                    if source.tracks.count > Self.shortCount {
                        Button(showsAll ? "Show less" : "Show all \(source.tracks.count)") {
                            withAnimation(Motion.toggle) { showsAll.toggle() }
                        }
                        .font(.appSystem(size: 13, weight: .semibold))
                        .foregroundColor(.accentText)
                        .buttonStyle(.plain)
                    }
                }
                NostrTrackList(tracks: shown)
            }
            NostrPlaylistShelf()
        }
        .task(id: followCount) { await source.load() }
        .onReceive(FeedService.shared.$followedPubkeys.map(\.count).removeDuplicates()) { followCount = $0 }
        // Wavlake's lists arriving (dedupe) or a block: judge again.
        .onReceive(MusicFeedState.shared.$listings) { _ in source.refresh() }
        .onReceive(ConfigService.shared.$config.map(\.blockedNpubsPerAccount).removeDuplicates()) { _ in source.refresh() }
    }
}
