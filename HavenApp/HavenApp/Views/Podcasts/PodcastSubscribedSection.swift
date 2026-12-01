import SwiftUI

/// "Subscribed": the shows in your kind 10054, and the "Share my shows"
/// switch. Off by default: the list is encrypted to your key and only your
/// devices read it (Logen 2026-12-01, call C).
struct PodcastSubscribedSection: View {
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            shareSwitch
            if store.privatePartUnreadable {
                Label("Some of your shows are private and can't be opened on this device.",
                      systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
            if store.list.isEmpty {
                emptyState
            } else {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(store.list.all) { item in
                        PodcastSubscribedRow(item: item)
                    }
                }
            }
        }
    }

    private var shareSwitch: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { store.isShared }, set: { store.setShared($0) })) {
                Text("Share my shows")
                    .font(.appSystem(size: 15, weight: .semibold))
            }
            .disabled(!store.canEdit || store.isSaving)
            Text(store.isShared
                 ? "Anyone can see the shows you subscribe to, and your followers' apps can suggest them."
                 : "Your shows are encrypted to your key. Only your devices can read them.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "star")
                .font(.appSystem(size: 30, weight: .semibold))
                .foregroundColor(.secondary)
            Text("No subscriptions yet")
                .font(.appSystem(size: 16, weight: .semibold))
            Text("Subscribe from a show's page, or add a show by its RSS link.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Add RSS link") { tabs.section = .add }
                .font(.appSystem(size: 14, weight: .semibold))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

/// One subscription, with its title and cover from the feed or show.
private struct PodcastSubscribedRow: View {
    let item: PodcastSubscription
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        Button { tabs.open(.show(PodcastShowRef(item))) } label: {
            switch item {
            case .feed(let url):
                let feed = feeds.feed(url)
                PodcastShowRow(title: feed?.title ?? PodcastFormat.host(url),
                               subtitle: feed?.author ?? PodcastFormat.host(url),
                               art: feed?.imageURL.flatMap(PodcastEpisodeRef.httpURL))
            case .show(let pubkey):
                let show = shows.show(pubkey)
                PodcastShowRow(title: show?.title ?? "Podcast on Nostr",
                               subtitle: show.map { "\($0.episodes.count) episodes" } ?? "Nostr show",
                               art: show?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                               badge: "Nostr")
            }
        }
        .buttonStyle(.plain)
        .task {
            switch item {
            case .feed(let url): await feeds.load(url)
            case .show(let pubkey): if shows.show(pubkey) == nil { await shows.load(pubkey) }
            }
        }
    }
}
