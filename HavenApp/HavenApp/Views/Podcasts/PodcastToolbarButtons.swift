import SwiftUI

/// The Podcasts tab's top-right controls: Add RSS link (opens that page in
/// the tab) and Your shows (the Audio sheet at Yours, where your shows,
/// songs and albums are, with New episode on each show).
struct PodcastToolbarButtons: View {
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        HStack(spacing: 4) {
            IconFilterButton(icon: "link.badge.plus", tooltip: "Add RSS link",
                             isSelected: tabs.path.last == .addFeed, color: .havenPurple) {
                PodcastToolbarActions.addFeed()
            }
            #if os(macOS)
            .help("Follow a show by its RSS link")
            #endif
            IconFilterButton(icon: "mic.circle", tooltip: "Your shows", isSelected: false, color: .havenPurple) {
                PodcastToolbarActions.yourShows()
            }
            #if os(macOS)
            .help("Shows, songs and albums you publish")
            #endif
        }
    }
}

/// The same, as items for the compact toolbar menu.
struct PodcastToolbarMenuItems: View {
    var body: some View {
        Button { PodcastToolbarActions.addFeed() } label: { Label("Add RSS link", systemImage: "link.badge.plus") }
        Button { PodcastToolbarActions.yourShows() } label: { Label("Your shows", systemImage: "mic.circle") }
    }
}

@MainActor
enum PodcastToolbarActions {
    static func addFeed() {
        let tabs = PodcastsTabState.shared
        if tabs.path.last != .addFeed { tabs.path = [.addFeed] }
    }

    static func yourShows() {
        AudioPublishSheetState.shared.open(.episode, yours: true)
    }
}
