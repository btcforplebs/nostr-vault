import SwiftUI

/// Hides the feed's trailing pill on the Audio feed's Podcasts tab, which
/// has no controls (its filter menu was removed, Music-style plan §3), so an
/// empty pill never sits in the top bar.
struct AudioTopBarGate<Content: View>: View {
    let isAudioFeed: Bool
    @ViewBuilder let content: Content
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        if !(isAudioFeed && tabs.tab == .podcasts) { content }
    }
}
