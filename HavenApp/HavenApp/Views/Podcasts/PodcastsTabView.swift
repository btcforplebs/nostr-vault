import SwiftUI

/// The Audio feed's Podcasts tab: one page of sections (My shows, New
/// episodes, From your follows, Hop 2, Mentioned) under a search field, with
/// Show / Sort in the top-right menu (`PodcastsToolbarButtons`). Show and
/// episode pages, and Add RSS link, open in place with a Back button.
struct PodcastsTabView: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                Color.clear.frame(height: 0).id(Self.topAnchor)
                if let page = tabs.path.last {
                    pageView(page).id(page)
                } else {
                    searchField
                    let filter = tabs.filter
                    if filter.isVisible(.myShows) { PodcastMyShowsSection() }
                    if filter.isVisible(.newEpisodes) { PodcastNewEpisodesSection() }
                    if filter.isVisible(.follows) || filter.isVisible(.hop2) || filter.isVisible(.mentioned) {
                        PodcastFollowsSection()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .onChange(of: tabs.path) { _, _ in proxy.scrollTo(Self.topAnchor, anchor: .top) }
        }
        .task(id: config.activeAccountHexPubkey) { await store.refresh() }
        .task { discovery.loadIfNeeded() }
    }

    private static let topAnchor = "podcasts.top"

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Search your shows and shows people share", text: $tabs.query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
            if !tabs.query.isEmpty {
                Button { tabs.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
    }

    @ViewBuilder
    private func pageView(_ page: PodcastsPage) -> some View {
        switch page {
        case .show(let show): PodcastShowPage(show: show, onBack: tabs.back)
        case .episode(let episode): PodcastEpisodePage(episode: episode, onBack: tabs.back)
        case .addFeed:
            VStack(alignment: .leading, spacing: 12) {
                MusicBackButton(action: tabs.back)
                Text("Add RSS link")
                    .font(.appSystem(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                PodcastAddFeedView()
            }
        }
    }
}

/// A section title with "Show all" / "Show less" at the right when the
/// section has more rows than its cap.
struct PodcastSectionHeader: View {
    let title: String
    var caption: String? = nil
    let section: PodcastsPageSection
    let count: Int
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.appSystem(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if tabs.query.isEmpty, PodcastsPageFilter.hasMore(count, section) {
                    Button(tabs.isExpanded(section) ? "Show less" : "Show all") {
                        withAnimation(Motion.toggle) { tabs.toggleExpanded(section) }
                    }
                    .buttonStyle(.plain)
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.accentText)
                }
            }
            if let caption {
                Text(caption)
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 4)
    }
}
