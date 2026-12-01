import SwiftUI

/// The Audio feed's toolbar: Music's controls on the Music tab, nothing yet
/// on the Podcasts tab.
struct AudioToolbarButtons: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        if tabs.tab == .music { MusicToolbarButtons() }
    }
}

/// The same for the overflow menu.
struct AudioToolbarMenuItems: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        if tabs.tab == .music { MusicToolbarMenuItems() }
    }
}
