import SwiftUI

/// The Audio feed's toolbar: Music's controls on the Music tab. Podcasts has
/// none; its shelves are the order, like Music's page (Music-style plan §3).
struct AudioToolbarButtons: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarButtons()
        case .podcasts: EmptyView()
        }
    }
}

/// The same for the overflow menu.
struct AudioToolbarMenuItems: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        switch tabs.tab {
        case .music: MusicToolbarMenuItems()
        case .podcasts: EmptyView()
        }
    }
}
