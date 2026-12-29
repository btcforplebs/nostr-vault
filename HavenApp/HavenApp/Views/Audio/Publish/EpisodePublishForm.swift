import SwiftUI

/// The Audio sheet's Episode form (UX plan item 6): pick one of your shows
/// or make one inline ("Publish as me" by default, a separate show key under
/// More options), then the episode itself.
struct EpisodePublishForm: View {
    var initialShow: String? = nil
    var startWithNewShow = false

    @ObservedObject private var own = OwnPodcastShows.shared
    @ObservedObject private var loader = PodcastNostrShowLoader.shared
    @State private var show: String?
    @State private var makingShow = false
    /// Bumped for a fresh episode form after one goes out.
    @State private var episodeID = UUID()
    @State private var started = false
    /// The episode form below holds something typed or uploaded.
    @State private var hasWork = false
    @State private var leaving: DiscardQuestion?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if makingShow {
                PodcastShowEditorView(editing: nil, onBack: { makingShow = false }, onCreated: { key in
                    show = key
                    makingShow = false
                    Task { await own.refresh() }
                })
            } else {
                picker
                if let show {
                    if loader.show(show) == nil {
                        Text("This show isn't out yet. Finish setting it up on the Podcasts tab first.")
                            .font(.appSystem(size: 13)).foregroundColor(.secondary)
                    } else {
                        PodcastNewEpisodeView(show: show, onBack: { episodeID = UUID() }, showsHeader: false)
                            .id(episodeID)
                    }
                }
            }
        }
        .onPreferenceChange(UnsentAudioWork.self) { new in
            MainActor.assumeIsolated { hasWork = new }
        }
        .asksToDiscard($leaving, title: "Discard this episode?")
        .task {
            if !started {
                started = true
                show = initialShow
                makingShow = startWithNewShow
            }
            await own.refresh()
            if show == nil, !makingShow { show = own.keys.first }
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Show").font(.appSystem(size: 13, weight: .semibold))
            Menu {
                ForEach(own.keys, id: \.self) { key in
                    Button { show = key } label: {
                        Label(name(key), systemImage: show == key ? "checkmark" : "mic")
                    }
                }
                if !own.keys.isEmpty { Divider() }
                Button { $leaving.leave(changed: hasWork) { makingShow = true } } label: { Label("New show…", systemImage: "plus") }
            } label: {
                HStack {
                    Image(systemName: "mic")
                    Text(show.map(name) ?? (own.keys.isEmpty ? "Make your first show" : "Pick a show"))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.appSystem(size: 12)).foregroundColor(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            #if os(macOS)
            .menuStyle(.button)
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel("Show: \(show.map(name) ?? "none picked")")
            if own.keys.isEmpty {
                Button { makingShow = true } label: { Label("New show", systemImage: "mic.badge.plus") }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func name(_ key: String) -> String { loader.show(key)?.title ?? "Your show" }
}
