import AVFoundation
import Foundation
import LiveKit

/// Music in the voice room (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md): you play
/// a song from the Audio tab or the player ("Play in room", RoomSong) into
/// the room and everyone hears it as you, mixed
/// into your microphone track by LiveKit's SoundPlayer (`.localAndRemote`:
/// you hear it too), scaled by RoomMusicGain.roomMusicGain. No second track,
/// no server change, no sliders. The microphone track stays live while it
/// plays, so your face lights up for the room, but your voice is its own
/// switch (RoomVoiceMix): with the mic button off, only the song goes out.
/// Talking or muting never stops the song; Stop, leaving, or the song ending
/// does, and then a silent voice becomes a real mute. `nv.nowplaying`
/// (RoomNowPlaying) says who plays what; a newcomer gets it resent.
///
/// Its own object, so the now-playing row redraws without everything that
/// watches GroupVoiceService. Android twin: service/groups/RoomMusic.kt;
/// web: net/room-music.js.
extension RoomSong {
    /// The player's item, or nil for what can't go into the room.
    @MainActor init?(player item: PlayerTrack) {
        var address: String?
        var episode = false
        var web = false
        switch item.source {
        case .nostrTrack(let a)?: address = a
        case .episode?: episode = true
        case .web?: web = true
        case .wavlake?, nil: break
        }
        guard let song = RoomSong.playerItem(
            title: item.title, artist: item.artist.isEmpty ? nil : item.artist, artworkURL: item.artworkURL,
            audioURL: item.audioURL, isLive: item.isLive, isVideo: item.isVideo,
            isEpisode: episode || item.podcast != nil, isWeb: web, nostrAddress: address,
            page: item.wavlake?.pageURL, relays: ConfigService.shared.config.writeRelays) else { return nil }
        self = song
    }
}

@MainActor
final class RoomMusic: ObservableObject {
    /// Your own music, from the tap to Stop.
    enum Mine: Equatable {
        case idle
        case loading(RoomSong)
        case playing(RoomSong)

        /// The song loading or playing.
        var song: RoomSong? {
            switch self {
            case .idle: return nil
            case .loading(let song), .playing(let song): return song
            }
        }
    }

    @Published private(set) var mine: Mine = .idle
    /// Who in the room is playing what, you included.
    @Published private(set) var room = RoomNowPlaying()
    /// Why the last start failed, for the room screen; cleared on the next try.
    @Published private(set) var failure: String?
    /// You are in a live room and may talk: "Play in room" shows. Set by
    /// GroupVoiceService, so song rows watch this object, not the session.
    @Published var canPlay = false

    /// Sends `nv.nowplaying` bytes to everyone (nil) or these identities.
    var publish: (Data, [String]?) async -> Bool = { _, _ in false }
    /// Makes the microphone track live for the song, your voice left as the
    /// mic button has it (false when it can't); set by the room.
    var trackOn: () async -> Bool = { false }
    /// Your song is over: the track goes off again if your voice is off.
    var trackDone: () async -> Void = {}

    private static let soundName = "nv-room-music"
    private var handle: SoundHandle?
    private var file: URL?
    private var watch: Task<Void, Never>?
    private var run = 0
    private var me = ""

    var isPlayingMine: Bool { if case .playing = mine { return true } else { return false } }
    var isBusy: Bool { mine != .idle }

    /// Whether you may start music now: nobody else's is playing. Your own
    /// may be: a new song replaces it.
    func canStart(me: String) -> Bool { room.canStart(me: me.lowercased()) }

    // MARK: - Your music

    /// Plays `song` into the room as `me`: microphone on, song fetched to a
    /// file, decoded and played to you and the room, then announced. Your
    /// song already on stops first; the new link tells the room.
    func play(_ song: RoomSong, me: String) async {
        let me = me.lowercased()
        guard canStart(me: me) else { return }
        if mine != .idle { await silence() }
        run += 1
        let thisRun = run
        self.me = me
        failure = nil
        mine = .loading(song)

        guard await trackOn() else {
            return fail(thisRun, "Music goes out through your microphone. Allow the microphone for Nostr Vault in Settings to play.")
        }
        guard thisRun == run else { return }
        guard let local = await Self.fetch(song.urls) else { return fail(thisRun, "Couldn't get that song.") }
        guard thisRun == run else { try? FileManager.default.removeItem(at: local); return }
        // Quieter than the voice under it (RoomMusicGain.roomMusicGain); the
        // original is not needed once the scaled copy exists.
        let scaled = await Task.detached(priority: .userInitiated) { RoomMusicGain.scaledCopy(of: local) }.value
        try? FileManager.default.removeItem(at: local)
        guard let scaled else { return fail(thisRun, "Couldn't play that song.") }
        guard thisRun == run else { try? FileManager.default.removeItem(at: scaled); return }
        file = scaled
        let length = Self.seconds(of: scaled)
        do {
            let sound = try await SoundPlayer.shared.prepare(fileURL: scaled, named: Self.soundName)
            guard thisRun == run else { await sound.release(); return }
            handle = sound
            try await sound.play(options: SoundPlaybackOptions(mode: .replace, destination: .localAndRemote))
        } catch {
            return fail(thisRun, "Couldn't play that song.")
        }
        guard thisRun == run else { return }
        mine = .playing(song)
        room.apply(.playing(song.link), from: me)
        if let data = RoomNowPlaying.encode(song.link) { _ = await publish(data, nil) }
        watchForEnd(thisRun, after: length)
    }

    /// Stops your music and tells the room. Safe when nothing plays.
    func stop() async {
        guard mine != .idle else { return }
        let announced = isPlayingMine
        await silence()
        await trackDone()
        if announced { _ = await publish(Data(), nil) }
    }

    // MARK: - Room events

    /// A `nv.nowplaying` packet from someone else.
    func received(_ wire: RoomNowPlaying.Wire, from pubkey: String) {
        room.apply(wire, from: pubkey)
    }

    /// Someone came in: if you are playing, they hear what (only them).
    func newcomer(_ identity: String) async {
        guard case .playing(let song) = mine, let data = RoomNowPlaying.encode(song.link) else { return }
        _ = await publish(data, [identity])
    }

    /// The people in the room now (others, as pubkeys); anyone gone is cleared.
    func roster(_ pubkeys: Set<String>, me: String) {
        var keep = pubkeys
        keep.insert(me.lowercased())
        var next = room
        next.keepOnly(keep)
        if next != room { room = next }
    }

    /// The room is gone: stop without telling anyone (nobody is there).
    func roomGone() async {
        await silence()
        room.clear()
        failure = nil
    }

    // MARK: - Helpers

    private func fail(_ thisRun: Int, _ why: String) {
        guard thisRun == run else { return }
        mine = .idle
        failure = why
        Task {
            await silence()
            await trackDone()
        }
    }

    private func silence() async {
        run += 1
        watch?.cancel()
        watch = nil
        let sound = handle
        handle = nil
        if let sound { await sound.release() }
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        if !me.isEmpty { room.apply(.stopped, from: me) }
        mine = .idle
    }

    /// SoundPlayer says nothing when a song ends, and its room side keeps
    /// reading "playing" after the last sample (seen on a local LiveKit): stop
    /// at the file's own length, or sooner when it reports it stopped.
    private func watchForEnd(_ thisRun: Int, after length: TimeInterval?) {
        watch?.cancel()
        let end = Date().addingTimeInterval((length ?? 3600) + 0.5)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, thisRun == self.run, let sound = self.handle else { return }
                if Date() >= end, thisRun == self.run {
                    await self.stop()
                    return
                }
                if await !sound.isPlaying() {
                    guard thisRun == self.run else { return }
                    await self.stop()
                    return
                }
            }
        }
    }

    /// How long the file plays, from its own frames; nil when unreadable.
    private static func seconds(of file: URL) -> TimeInterval? {
        guard let f = try? AVAudioFile(forReading: file), f.fileFormat.sampleRate > 0 else { return nil }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// The song as a local file (SoundPlayer reads files only): its own
    /// file, else downloaded from its link or a fallback into the caches folder.
    private static func fetch(_ urls: [URL]) async -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("room-music", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in urls {
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
            let target = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            do {
                if url.isFileURL {
                    try FileManager.default.copyItem(at: url, to: target)
                    return target
                }
                guard url.scheme == "https" || url.scheme == "http" else { continue }
                let (tmp, response) = try await URLSession.shared.download(from: url)
                guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
                    try? FileManager.default.removeItem(at: tmp)
                    continue
                }
                try FileManager.default.moveItem(at: tmp, to: target)
                return target
            } catch {
                continue
            }
        }
        return nil
    }
}
