import SwiftUI

/// "▶ Name · Song" under the room's faces while someone plays music into it
/// (RoomMusic). Yours: Stop. Someone else's (a Nostr song or a Wavlake
/// page, looked up for its name and cover): one tap opens the song in the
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
    /// Someone else's song, once looked up.
    @State private var track: Found?
    /// Your own, as you started it.
    @State private var own: RoomSong?
    @State private var opening = false

    /// A looked-up song: a Nostr song or a Wavlake one.
    enum Found {
        case nostr(NostrTrack)
        case wavlake(WavlakeTrack)

        var title: String {
            switch self {
            case .nostr(let t): return t.title
            case .wavlake(let t): return t.title
            }
        }

        var artworkURL: URL? {
            switch self {
            case .nostr(let t): return t.artworkURL
            case .wavlake(let t): return t.artworkURL
            }
        }
    }

    private var mine: Bool { entry.pubkey == me.lowercased() }
    private var name: String { mine ? "You" : groups.memberName(entry.pubkey, profiles: nostrService.profiles) }
    private var song: String {
        own?.title ?? track?.title ?? (Self.lookedUp(entry.link) ? "…" : "a song")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.fill")
                .font(.appSystem(size: 12, weight: .bold))
                .foregroundColor(.green)
            if let art = own?.artworkURL ?? track?.artworkURL {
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
            if mine, case .playing(let song) = GroupVoiceService.shared.music.mine, song.link == entry.link {
                own = song
                track = nil
            } else {
                own = nil
                track = await Self.resolve(entry.link)
            }
        }
    }

    private func open() {
        if let track {
            play(track)
        } else if !Self.lookedUp(entry.link), let url = URL(string: entry.link) {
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

    private func play(_ found: Found) {
        let item: PlayerTrack
        switch found {
        case .nostr(let track):
            let artist = track.artist ?? nostrService.profiles[track.pubkey]?.bestName
            NostrSongZapTags.remember([track])
            item = PlayerTrack(track, artistName: artist)
        case .wavlake(let track):
            item = PlayerTrack(track)
        }
        let player = MusicPlayerService.shared
        player.play(tracks: [item], startAt: 0)
        minimise()
        player.showsPlayer = true
    }

    /// Whether a link names a song this row looks up (else it opens as a page).
    static func lookedUp(_ link: String) -> Bool {
        RoomNowPlaying.songAddress(of: link) != nil || wavlakeId(link) != nil
    }

    private static func wavlakeId(_ link: String) -> String? {
        URL(string: link).flatMap(WavlakeLink.trackId(from:))
    }

    /// The song a link names: a Wavlake track page from Wavlake, a
    /// `nostr:naddr1…` from relays; nil for any other link or when nothing has it.
    static func resolve(_ link: String) async -> Found? {
        if let id = wavlakeId(link) {
            return (try? await WavlakeAPI.track(id)).map(Found.wavlake)
        }
        return await resolveNostr(link).map(Found.nostr)
    }

    /// The song a `nostr:naddr1…` link names, from the hint relays, your
    /// relay and a few read relays; nil for an https link or when nothing has it.
    static func resolveNostr(_ link: String) async -> NostrTrack? {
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
