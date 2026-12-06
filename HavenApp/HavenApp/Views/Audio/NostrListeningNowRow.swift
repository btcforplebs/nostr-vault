import Combine
import SwiftUI

/// "Listening now" in the Music tab (gruuv fit item 5): who you follow is
/// playing what (kind 30315 music statuses). A tap opens their profile.
/// Hidden while nobody is.
struct NostrListeningNowRow: View {
    @ObservedObject private var source = NostrNowPlayingSource.shared
    @ObservedObject private var nostr = NostrService.shared
    @State private var followCount = FeedService.shared.followedPubkeys.count
    @State private var profile: IdentifiableString?

    var body: some View {
        Group {
            if !source.playing.isEmpty {
                MusicSectionHeader(title: "Listening now") { EmptyView() }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(source.playing) { status in
                            Button { profile = IdentifiableString(id: status.pubkey) } label: { chip(status) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(name(status.pubkey)) is listening to \(status.text)")
                        }
                    }
                }
                .onAppear {
                    let missing = Set(source.playing.map(\.pubkey)).filter { nostr.profiles[$0] == nil }
                    if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
                }
            }
        }
        .task(id: followCount) { await source.load() }
        .onReceive(FeedService.shared.$followedPubkeys.map(\.count).removeDuplicates()) { followCount = $0 }
        .onReceive(ConfigService.shared.$config.map(\.blockedNpubsPerAccount).removeDuplicates()) { _ in source.refresh() }
        .sheet(item: $profile) { p in
            ProfileView(pubkey: p.id, onDismiss: { profile = nil })
                .environmentObject(nostr)
                .environmentObject(ConfigService.shared)
        }
    }

    private func name(_ pubkey: String) -> String { nostr.profiles[pubkey]?.bestName ?? "Someone" }

    private func chip(_ status: NostrNowPlaying) -> some View {
        HStack(spacing: 8) {
            AvatarView(url: nostr.profiles[status.pubkey]?.pictureURL, pubkey: status.pubkey, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(name(status.pubkey)).font(.appSystem(size: 13, weight: .semibold)).lineLimit(1)
                Text(status.text).font(.appSystem(size: 12)).foregroundColor(.secondary).lineLimit(1)
            }
            .frame(maxWidth: 180, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}
