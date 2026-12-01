import SwiftUI

/// The Audio feed: Music and Podcasts tabs over one shared player.
/// The Music tab is the Wavlake browser exactly as it was.
struct AudioBrowserView: View {
    @ObservedObject private var tabs = AudioTabState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Audio", selection: $tabs.tab) {
                ForEach(AudioTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 12)

            switch tabs.tab {
            case .music: MusicBrowserView()
            case .podcasts: AudioPodcastsPlaceholder()
            }
        }
    }
}
