import SwiftUI

/// "Add RSS link": paste a show's feed link, see that it reads as a podcast,
/// then open it or subscribe. Only that one feed is fetched, on the device.
struct PodcastAddFeedView: View {
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @State private var text = ""
    @State private var checking = false
    @State private var found: (url: String, feed: PodcastFeed)?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste a show's RSS link. Most podcast hosts and show pages list one.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                field
                Button(action: check) {
                    if checking { ProgressView().controlSize(.small) } else { Text("Check") }
                }
                .font(.appSystem(size: 14, weight: .semibold))
                .disabled(checking || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
            if let found { preview(url: found.url, feed: found.feed) }
        }
        .onChange(of: text) { _, _ in found = nil; error = nil }
    }

    private var field: some View {
        TextField("https://example.com/feed.xml", text: $text)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
            .onSubmit(check)
    }

    private func preview(url: String, feed: PodcastFeed) -> some View {
        let item = PodcastSubscription.feed(url)
        let subscribed = store.contains(item)
        return VStack(alignment: .leading, spacing: 10) {
            Button { tabs.open(.show(.feed(url))) } label: {
                PodcastShowRow(title: feed.title.isEmpty ? PodcastFormat.host(url) : feed.title,
                               subtitle: PodcastCountText.episodes(feed.playableEpisodes.count),
                               art: feed.imageURL.flatMap(PodcastEpisodeRef.httpURL))
            }
            .buttonStyle(.plain)
            Button {
                subscribed ? store.unsubscribe(item) : store.subscribe(item)
            } label: {
                Label(subscribed ? "Subscribed" : "Subscribe",
                      systemImage: subscribed ? "checkmark" : "plus")
                    .font(.appSystem(size: 14, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canEdit || store.isSaving)
        }
    }

    private func check() {
        guard !checking else { return }
        guard let url = PodcastSubscription.feedURL(text) else {
            error = "That isn't a web link."
            return
        }
        checking = true
        error = nil
        Task {
            await PodcastFeedLoader.shared.load(url, force: true)
            checking = false
            switch PodcastFeedLoader.shared.state(url) {
            case .loaded(let feed): found = (url, feed)
            case .failed(let message): error = message
            default: error = "That link isn't a podcast feed."
            }
        }
    }
}
