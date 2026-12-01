import SwiftUI

/// A show to open: cover, title, one line under it.
struct PodcastShowRow: View {
    let title: String
    let subtitle: String
    let art: URL?
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            MusicArtwork(url: art, size: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 5) {
                    if let badge {
                        Text(badge)
                            .font(.appSystem(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.2)))
                    }
                    Text(subtitle).lineLimit(1)
                }
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// An episode in a list: tap the row to open it, the button to play it.
struct PodcastEpisodeRow: View {
    let episode: PodcastEpisodeRef
    let onOpen: () -> Void
    @ObservedObject private var player = MusicPlayerService.shared

    var body: some View {
        let isCurrent = player.current?.id == episode.playerID
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(isCurrent ? .accentText : .primary)
                    .lineLimit(2)
                Text(PodcastFormat.line(published: episode.published, duration: episode.duration))
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the episode")

            PodcastPlayButton(episode: episode, size: 30)
        }
        .padding(.vertical, 6)
    }
}

/// Play, or pause / resume when this episode is the one loaded.
struct PodcastPlayButton: View {
    let episode: PodcastEpisodeRef
    var size: CGFloat = 30
    @ObservedObject private var player = MusicPlayerService.shared

    var body: some View {
        let playing = player.current?.id == episode.playerID && player.isPlaying
        Button { PodcastPlayback.toggle(episode) } label: {
            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                .font(.appSystem(size: size))
                .foregroundColor(.accentText)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause" : "Play")
    }
}

/// "Listed by Alice and 3 others" for a discovery row.
struct PodcastPeopleLine {
    @MainActor
    static func text(_ people: PodcastDiscoveryPeople, verb: String) -> String {
        guard let first = people.pubkeys.first else { return "" }
        let name = NostrService.shared.profiles[first]?.bestName ?? "someone"
        let others = people.count - 1
        if others <= 0 { return "\(verb) by \(name)" }
        return "\(verb) by \(name) and \(others) other\(others == 1 ? "" : "s")"
    }

    /// "Alice" or "Alice and 3 others", for a shelf tile.
    @MainActor
    static func names(_ people: PodcastDiscoveryPeople) -> String {
        guard let first = people.pubkeys.first else { return "" }
        let name = NostrService.shared.profiles[first]?.bestName ?? "someone"
        let others = people.count - 1
        return others <= 0 ? name : "\(name) and \(others) other\(others == 1 ? "" : "s")"
    }
}

enum PodcastFormat {
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func line(published: Date?, duration: Int?) -> String {
        var parts: [String] = []
        if let published { parts.append(dateFormatter.string(from: published)) }
        if let duration, duration > 0 { parts.append(length(duration)) }
        return parts.joined(separator: " · ")
    }

    /// "1 h 4 min", "38 min", "45 s".
    static func length(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60
        if h > 0 { return m > 0 ? "\(h) h \(m) min" : "\(h) h" }
        if m > 0 { return "\(m) min" }
        return "\(seconds) s"
    }

    static func host(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }
}
