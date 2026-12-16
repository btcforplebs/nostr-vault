import XCTest
@testable import MediaLogic

/// Music in the voice room: the `nv.nowplaying` wire (one plain link, empty =
/// stopped) and who the room shows as playing.
final class RoomNowPlayingTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    private var songLink: String {
        "nostr:" + SongShare.naddr(address: "36787:\(a):my-song", relays: ["wss://relay.example.com"])!
    }

    func testSongLinkRoundTrips() {
        let data = RoomNowPlaying.encode(songLink)!
        XCTAssertEqual(String(data: data, encoding: .utf8), songLink, "plain UTF-8, nothing else")
        XCTAssertEqual(RoomNowPlaying.decode(data, topic: RoomNowPlaying.topic), .playing(songLink))
        XCTAssertEqual(RoomNowPlaying.songAddress(of: songLink), "36787:\(a):my-song")
    }

    func testHttpsLinkIsAllowed() {
        let link = "https://wavlake.com/track/abc"
        XCTAssertEqual(RoomNowPlaying.decode(RoomNowPlaying.encode(link)!, topic: RoomNowPlaying.topic), .playing(link))
        XCTAssertNil(RoomNowPlaying.songAddress(of: link))
    }

    func testEmptyIsStopped() {
        XCTAssertEqual(RoomNowPlaying.encode(""), Data())
        XCTAssertEqual(RoomNowPlaying.decode(Data(), topic: RoomNowPlaying.topic), .stopped)
    }

    func testRejectsJunk() {
        let t = RoomNowPlaying.topic
        XCTAssertNil(RoomNowPlaying.decode(Data(songLink.utf8), topic: "nostr.reaction"), "other topic")
        XCTAssertNil(RoomNowPlaying.decode(Data("http://x.com/a".utf8), topic: t), "http")
        XCTAssertNil(RoomNowPlaying.decode(Data("{\"link\":\"https://x.com\"}".utf8), topic: t), "JSON")
        XCTAssertNil(RoomNowPlaying.decode(Data((songLink + "\nhi").utf8), topic: t), "two lines")
        XCTAssertNil(RoomNowPlaying.decode(Data(" \(songLink)".utf8), topic: t), "nothing is trimmed")
        XCTAssertNil(RoomNowPlaying.decode(Data("nostr:naddr1qqqq".utf8), topic: t), "bad checksum")
        let long = "https://x.com/" + String(repeating: "a", count: 1100)
        XCTAssertNil(RoomNowPlaying.decode(Data(long.utf8), topic: t), "over 1024")
        XCTAssertNil(RoomNowPlaying.encode(long))
        XCTAssertNil(RoomNowPlaying.decode(Data([0xff, 0xfe]), topic: t), "not UTF-8")
    }

    func testNewestPlayerWinsAndStopClears() {
        var s = RoomNowPlaying()
        XCTAssertNil(s.current)
        XCTAssertTrue(s.canStart(me: a))
        s.apply(.playing("https://x.com/1"), from: b)
        XCTAssertEqual(s.current?.pubkey, b)
        XCTAssertFalse(s.canStart(me: a), "one at a time")
        s.apply(.playing(songLink), from: a)
        XCTAssertEqual(s.current?.pubkey, a, "two racing: the newest shows")
        s.apply(.stopped, from: a)
        XCTAssertEqual(s.current?.pubkey, b)
        s.left(b)
        XCTAssertNil(s.current, "a player who leaves is cleared")
    }

    func testOwnEntryDoesNotBlockMe() {
        var s = RoomNowPlaying()
        s.apply(.playing(songLink), from: a)
        XCTAssertTrue(s.canStart(me: a))
    }

    func testKeepOnlyDropsMissedLeaves() {
        var s = RoomNowPlaying()
        s.apply(.playing(songLink), from: a)
        s.apply(.playing(songLink), from: b)
        s.keepOnly([a])
        XCTAssertEqual(Set(s.entries.keys), [a])
    }
}
