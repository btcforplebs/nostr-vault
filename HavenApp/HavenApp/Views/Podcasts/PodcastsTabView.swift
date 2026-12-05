import SwiftUI

/// The Audio feed's Podcasts tab, laid out like Music: under a search field,
/// shelves for Shared by your follows, Podcasters to follow, New shows to
/// try, New episodes and Your shows (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md
/// §2). No filter menu; the shelves are the order. Show and episode pages,
/// and Add RSS link, open in place with a Back button.
struct PodcastsTabView: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var config = ConfigService.shared

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: 0).id(Self.topAnchor)
                if let page = tabs.path.last {
                    pageView(page).id(page)
                } else {
                    searchField
                    PodcastFollowsSection()
                    PodcastNewEpisodesSection()
                    PodcastMyShowsSection()
                    PodcastPublishedShowsSection()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .onChange(of: tabs.path) { _, _ in proxy.scrollTo(Self.topAnchor, anchor: .top) }
        }
        .task(id: config.activeAccountHexPubkey) { await store.refresh() }
        // Your own shows (Shows you publish, New episodes): again after a
        // page closes, since a new show or episode may have just gone out.
        .task(id: OwnShowsKey(account: config.activeAccountHexPubkey, depth: tabs.path.count)) {
            await OwnPodcastShows.shared.refresh()
        }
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
        case .newShow: PodcastShowEditorView(editing: nil, onBack: tabs.back)
        case .editShow(let show): PodcastShowEditorView(editing: show, onBack: tabs.back)
        case .manageShow(let show): PodcastManageShowPage(show: show, onBack: tabs.back)
        case .newEpisode(let show): PodcastNewEpisodeView(show: show, onBack: tabs.back)
        }
    }
}

/// A shelf title with "Show all N" / "Show less" at the right when the
/// shelf has more items than its cap, like Music's.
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
                    Button(tabs.isExpanded(section) ? "Show less" : "Show all \(count)") {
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

private struct OwnShowsKey: Equatable {
    let account: String
    let depth: Int
}
