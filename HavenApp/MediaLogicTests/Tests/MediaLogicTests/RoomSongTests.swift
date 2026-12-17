import XCTest
@testable import MediaLogic

/// "Play in room" (room music step 2): what a song from the Audio tab or the
/// player sends to the room, and what can't go.
final class RoomSongTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let relays = ["wss://relay.example.com"]

    func testNostrSongSendsItsNaddrAndAllItsAudio() throws {
        let track = try XCTUnwrap(NostrTrack.parse(
            kind: 36787, eventId: String(repeating: "e", count: 64), pubkey: a, createdAt: 1,
            tags: [["d", "my-song"], ["title", "Tide"], ["url", "https://cdn.example.com/a.mp3"],
                   ["imeta", "url https://mirror.example.com/a.mp3", "m audio/mpeg"]],
            content: ""))
        let song = try XCTUnwrap(RoomSong(track, artist: "Ann", relays: relays))
        XCTAssertEqual(song.link, "nostr:" + SongShare.naddr(address: "36787:\(a):my-song", relays: relays)!)
        XCTAssertEqual(RoomNowPlaying.songAddress(of: song.link), "36787:\(a):my-song")
        XCTAssertEqual(song.urls.map(\.absoluteString),
                       ["https://cdn.example.com/a.mp3", "https://mirror.example.com/a.mp3"])
        XCTAssertEqual(song.line, "Tide · Ann")
    }

    func testWavlakeSongSendsItsTrackPage() throws {
        let id = "11111111-2222-3333-4444-555555555555"
        let track = WavlakeTrack(id: id, title: "Song", artist: "Band", artistId: nil, albumId: nil, albumTitle: nil,
                                 albumArtUrl: nil, mediaUrl: "https://cdn.wavlake.com/x.mp3", duration: 120, msatTotal: nil)
        let song = try XCTUnwrap(RoomSong(track))
        XCTAssertEqual(song.link, "https://wavlake.com/track/\(id)")
        XCTAssertEqual(song.urls, [URL(string: "https://cdn.wavlake.com/x.mp3")!])
    }

    private func item(audio: String? = "https://x.example.com/a.mp3", live: Bool = false, video: Bool = false,
                      episode: Bool = false, web: Bool = false, address: String? = nil, page: URL? = nil) -> RoomSong? {
        RoomSong.playerItem(title: "T", artist: nil, artworkURL: nil, audioURL: audio.flatMap(URL.init(string:)),
                            isLive: live, isVideo: video, isEpisode: episode, isWeb: web,
                            nostrAddress: address, page: page, relays: relays)
    }

    func testPlayerItemLinks() {
        XCTAssertEqual(item(address: "36787:\(a):my-song")?.link,
                       "nostr:" + SongShare.naddr(address: "36787:\(a):my-song", relays: relays)!)
        XCTAssertEqual(item(page: URL(string: "https://wavlake.com/track/abc"))?.link, "https://wavlake.com/track/abc")
        XCTAssertEqual(item()?.link, "https://x.example.com/a.mp3", "the audio's own https URL")
        XCTAssertEqual(item()?.line, "T")
    }

    func testWhatCannotGo() {
        XCTAssertNil(item(live: true), "live stream")
        XCTAssertNil(item(video: true), "clip")
        XCTAssertNil(item(episode: true), "podcast episode")
        XCTAssertNil(item(web: true), "web page")
        XCTAssertNil(item(audio: nil), "no audio")
        XCTAssertNil(item(audio: "file:///tmp/a.mp3"), "no file from the player")
        XCTAssertNil(item(audio: "http://x.example.com/a.mp3"), "http has no valid room link")
        XCTAssertNil(item(address: "1:\(a):x"), "not a song kind")
    }
}
