import SwiftUI

/// The Audio feed's Podcasts tab (Audio plan B6): shows from your follows,
/// your subscriptions, and a pasted RSS link, with show and episode pages
/// opened in place. Episodes play in the app's one player.
struct PodcastsTabView: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                Color.clear.frame(height: 0).id(Self.topAnchor)
                if let page = tabs.path.last {
                    pageView(page).id(page)
                } else {
                    Picker("Podcasts", selection: $tabs.section) {
                        ForEach(PodcastsSection.allCases) { section in
                            Text(section.shortTitle).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    switch tabs.section {
                    case .follows: PodcastFollowsSection()
                    case .subscribed: PodcastSubscribedSection()
                    case .add: PodcastAddFeedView()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .onChange(of: tabs.path) { _, _ in proxy.scrollTo(Self.topAnchor, anchor: .top) }
        }
        .task(id: config.activeAccountHexPubkey) { await store.refresh() }
    }

    private static let topAnchor = "podcasts.top"

    @ViewBuilder
    private func pageView(_ page: PodcastsPage) -> some View {
        switch page {
        case .show(let show): PodcastShowPage(show: show, onBack: tabs.back)
        case .episode(let episode): PodcastEpisodePage(episode: episode, onBack: tabs.back)
        }
    }
}
