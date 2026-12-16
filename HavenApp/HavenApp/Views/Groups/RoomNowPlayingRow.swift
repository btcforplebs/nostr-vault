import SwiftUI

/// "▶ Name · Song" under the room's faces while someone plays music into it
/// (RoomMusic). Yours: Stop. Someone else's: one tap opens the song in the
/// player, loaded and paused (the player keeps quiet while a room is live,
/// MusicPlayerService.startPlayback), and the room is minimised and keeps
/// going. Android twin: ui/screens/groups/RoomNowPlayingRow.kt.
struct RoomNowPlayingRow: View {
    let entry: RoomNowPlaying.Entry
    let me: String
    /// Minimises the room so the opened song shows.
    var minimise: () -> Void = {}
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @Environment(\.openURL) private var openURL
    @State private var track: NostrTrack?
    @State private var opening = false

    private var mine: Bool { entry.pubkey == me.lowercased() }
    private var name: String { mine ? "You" : groups.memberName(entry.pubkey, profiles: nostrService.profiles) }
    private var song: String { track?.title ?? (RoomNowPlaying.songAddress(of: entry.link) == nil ? "a song" : "…") }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.fill")
                .font(.appSystem(size: 12, weight: .bold))
                .foregroundColor(.green)
            if let art = track?.artworkURL {
                MusicArtwork(url: art, size: 32).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Text("\(name) · \(song)")
                .font(.appSystem(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if mine {
                Button("Stop") { Task { await GroupVoiceService.shared.music.stop() } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("roomMusicStop")
            } else if opening {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "chevron.right").foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformSecondaryGroupedBackground))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { if !mine { open() } }
        .accessibilityElement(children: mine ? .contain : .ignore)
        .accessibilityLabel("\(name) is playing \(song)")
        .accessibilityHint(mine ? "" : "Opens the song, paused")
        .accessibilityAddTraits(mine ? [] : .isButton)
        .accessibilityIdentifier("roomNowPlaying")
        .task(id: entry.link) {
            // Your own song is known already; anyone else's is looked up.
            if mine, case .playing(let own, _) = GroupVoiceService.shared.music.mine {
                track = own
            } else {
                track = await Self.resolve(entry.link)
            }
        }
    }

    private func open() {
        if let track {
            play(track)
        } else if RoomNowPlaying.songAddress(of: entry.link) == nil, let url = URL(string: entry.link) {
            minimise()
            openURL(url)
        } else {
            opening = true
            Task {
                let found = await Self.resolve(entry.link)
                opening = false
                track = found
                if let found { play(found) }
            }
        }
    }

    private func play(_ track: NostrTrack) {
        let artist = track.artist ?? nostrService.profiles[track.pubkey]?.bestName
        NostrSongZapTags.remember([track])
        let player = MusicPlayerService.shared
        player.play(tracks: [PlayerTrack(track, artistName: artist)], startAt: 0)
        minimise()
        player.showsPlayer = true
    }

    /// The song a `nostr:naddr1…` link names, from the hint relays, your
    /// relay and a few read relays; nil for an https link or when nothing has it.
    static func resolve(_ link: String) async -> NostrTrack? {
        guard let address = RoomNowPlaying.songAddress(of: link),
              let parts = QuoteReference.parseCoordinate(address) else { return nil }
        let config = ConfigService.shared.config
        var seen = Set<String>()
        let relays = ([config.nostrURL] + NostrService.ownListRelays(for: parts.pubkey) + Array(config.readRelays.prefix(3)))
            .filter { seen.insert($0).inserted }
        let events = await NostrService.shared.fetchEvents(
            filter: ["kinds": [parts.kind], "authors": [parts.pubkey], "#d": [parts.dTag], "limit": 3],
            from: relays, includeLoopback: true)
        return NostrTrack.latest(events.compactMap {
            NostrTrack.parse(kind: $0.kind, eventId: $0.id, pubkey: $0.pubkey, createdAt: Int($0.created_at),
                             tags: $0.tags, content: $0.content)
        }).first { !$0.deleted }
    }
}
