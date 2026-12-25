import SwiftUI

/// The player's streaming-sats row (F4 design §4d-§4e): the ⚡ pill
/// ("⚡ 10/min · 140 today") turns streaming off and on for this episode,
/// and Boost opens `BoostSheet`. The pill shows only while streaming is on
/// in Settings; Boost shows while someone here takes sats. Under them, why
/// streaming isn't paying (a cap, keysend-only recipients). Podcasts and
/// Nostr songs only. Android twin `ui/screens/audio/StreamPill.kt`.
struct StreamPill: View {
    let track: PlayerTrack
    @ObservedObject private var stream = ValueStreamService.shared
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    /// The song or episode Boost was opened on. It stays that one while the
    /// sheet is up, whatever plays next.
    @State private var boost: BoostTarget?

    private var payable: Bool {
        // Reads the loaders and profiles observed above, so it refreshes as they arrive.
        ValueStreamService.recipients(for: track).1.contains { $0.payable }
    }
    private var isPaused: Bool { stream.pausedEpisodes.contains(track.id) }

    var body: some View {
        // The sheet hangs on the outer stack: the next song may have no pill,
        // and that must not close a boost someone is writing.
        VStack(spacing: 0) { row }
            .sheet(item: $boost) { boost in
                // Who gets it is read for the boosted track, so a profile that arrives late still counts.
                let who = ValueStreamService.recipients(for: boost.track)
                BoostSheet(track: boost.track, show: who.show, recipients: who.1, seconds: boost.seconds)
            }
    }

    @ViewBuilder private var row: some View {
        if applies {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    if stream.settings.enabled && payable { pill }
                    if payable { boostButton }
                }
                if stream.settings.enabled, let note = stream.note {
                    Text(note)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .task(id: track.id) { nostr.fetchMissingProfiles(for: keysToLoad) }
        }
    }

    private var applies: Bool {
        track.podcast != nil || ValueStreamService.songAuthor(track) != nil
    }

    /// A Nostr show's verified hosts and a song's author: their kind 0 holds the address.
    private var keysToLoad: [String] {
        var keys: [String] = []
        if case .nostr(let key)? = track.podcast?.show { keys += shows.show(key)?.hosts ?? [] }
        if let author = ValueStreamService.songAuthor(track) { keys.append(author) }
        return keys
    }

    private var pill: some View {
        Button {
            if isPaused { stream.pausedEpisodes.remove(track.id) } else { stream.pausedEpisodes.insert(track.id) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isPaused ? "bolt.slash.fill" : "bolt.fill")
                Text(isPaused ? "Streaming off" : "\(stream.settings.satsPerMinute)/min · \(stream.paidToday) today")
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(.appSystem(size: 14, weight: .semibold))
            .foregroundColor(isPaused ? .secondary : .orange)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill((isPaused ? Color.secondary : Color.orange).opacity(0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPaused
            ? "Streaming sats off for this episode"
            : "Streaming \(stream.settings.satsPerMinute) sats a minute, \(stream.paidToday) sats paid today")
        .accessibilityHint(isPaused ? "Turns streaming back on for this episode" : "Turns streaming off for this episode")
    }

    private var boostButton: some View {
        Button { boost = BoostTarget(track: track, seconds: MusicPlayerService.shared.elapsed) } label: {
            Label("Boost", systemImage: "paperplane.fill")
                .font(.appSystem(size: 14, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Send sats with a message")
    }
}

/// What a boost is for: the track and the moment Boost was tapped.
struct BoostTarget: Identifiable {
    let id = UUID()
    let track: PlayerTrack
    let seconds: Double
}
