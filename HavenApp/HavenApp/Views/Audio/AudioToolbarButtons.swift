import SwiftUI

/// The Audio feed's toolbar: Music's controls on the Music tab, the
/// Podcasts filter menu on the Podcasts tab.
struct AudioToolbarButtons: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarButtons()
        case .podcasts: PodcastsToolbarButtons()
        }
    }
}

/// The same for the overflow menu.
struct AudioToolbarMenuItems: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarMenuItems()
        case .podcasts: PodcastsToolbarMenuItems()
        }
    }
}
