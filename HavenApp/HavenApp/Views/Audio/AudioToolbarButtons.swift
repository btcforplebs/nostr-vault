import SwiftUI

/// The Audio feed's toolbar: Music's controls on the Music tab, Add RSS
/// link and Your shows on Podcasts, so the pill is never empty
/// (RESEARCH/NV_AUDIO_PUBLISH_UX_2026_12_06.md item 1).
struct AudioToolbarButtons: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarButtons()
        case .podcasts: PodcastToolbarButtons()
        }
    }
}

/// The same for the overflow menu.
struct AudioToolbarMenuItems: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarMenuItems()
        case .podcasts: PodcastToolbarMenuItems()
        }
    }
}
