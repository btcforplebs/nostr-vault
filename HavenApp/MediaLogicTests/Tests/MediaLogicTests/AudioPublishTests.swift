import XCTest
@testable import MediaLogic

/// F4 publish engine (design §1): what we write, we read back with our own
/// parsers, and the server rules.
final class AudioPublishTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }
    private lazy var owner = key("1")
    private lazy var showKey = key("4")
    private let sha = String(repeating: "ab", count: 32)

    private var audio: PublishedAudio {
        PublishedAudio(urls: ["https://blossom.nostr.build/\(sha).m4a", "https://blossom.primal.net/\(sha).m4a"],
                       mime: "audio/mp4", sha256: sha, size: 48_211_933, duration: 3127)
    }

    private func ev(_ t: AudioEventTemplate, by pubkey: String, id: String, at time: Int64 = 1_000) -> PodcastDiscoveryEvent {
        PodcastDiscoveryEvent(id: id, pubkey: pubkey, createdAt: time, kind: t.kind, tags: t.tags, content: t.content)
    }

    private var show: PodcastEventBuilder.Show {
        PodcastEventBuilder.Show(title: "Sand In The Streets", description: "Street music.",
                                 image: "https://img/a.jpg", websites: ["https://site"], owner: owner,
                                 guid: "show-guid", categories: ["Music"], language: "en")
    }

    // MARK: - Round trips through our readers

    func testShowAndEpisodeRoundTripThroughDiscoveryWithAVerifiedHost() {
        let episode = PodcastEventBuilder.Episode(title: "Ep 3", description: "Third.", notes: "# Notes",
                                                  audio: audio, publishedAt: 1_795_000_000, guid: "ep-3")
        let lists = PodcastEventBuilder.ownerLists(shows: [showKey])
        XCTAssertEqual(lists.map(\.kind), [10064, 10164])
        var index = PodcastDiscoveryIndex()
        index.ingest([ev(PodcastEventBuilder.show(show), by: showKey, id: "s"),
                      ev(PodcastEventBuilder.episode(episode), by: showKey, id: "e"),
                      ev(lists[0], by: owner, id: "l")])
        // The owner is a follow: the verified host lifts the show in.
        let r = index.result(in: WebGate.Web(own: [key("0")], web: [owner]))
        XCTAssertEqual(r.shows.count, 1)
        let s = r.shows[0]
        XCTAssertEqual(s.title, "Sand In The Streets")
        XCTAssertEqual(s.hosts, [owner])
        let e = s.episodes[0]
        XCTAssertEqual(e.title, "Ep 3")
        XCTAssertEqual(e.audioURL, audio.urls[0])
        XCTAssertEqual(e.mimeType, "audio/mp4")
        XCTAssertEqual(e.duration, 3127)
        XCTAssertEqual(e.published, 1_795_000_000)
        XCTAssertEqual(e.podcastIDs, [.episode("ep-3")])
    }

    func testAnEditedEpisodeKeepsItsGuidAndReplacesTheOld() {
        var ep = PodcastEventBuilder.Episode(title: "Typo", audio: audio, publishedAt: 1, guid: "ep-1")
        let old = ev(PodcastEventBuilder.episode(ep), by: showKey, id: "a", at: 1)
        ep.title = "Fixed"
        let new = ev(PodcastEventBuilder.episode(ep), by: showKey, id: "b", at: 2)
        let built = PodcastNostrShowBuilder.show(pubkey: showKey, events: [old, new])
        XCTAssertEqual(built.episodes.map(\.title), ["Fixed"])
    }

    func testSongRoundTripsThroughNostrTrack() {
        let song = MusicTrackBuilder.Song(d: "song-1", title: "Gutter Bloom", artist: "Logan", album: "Streets",
                                          image: "https://img/c.jpg", audio: audio, genres: ["Indie"])
        let t = MusicTrackBuilder.song(song)
        XCTAssertEqual(t.kind, 36787)
        let track = NostrTrack.parse(kind: t.kind, eventId: "x", pubkey: owner, createdAt: 1, tags: t.tags, content: t.content)
        XCTAssertEqual(track?.title, "Gutter Bloom")
        XCTAssertEqual(track?.artist, "Logan")
        XCTAssertEqual(track?.album, "Streets")
        XCTAssertEqual(track?.d, "song-1")
        XCTAssertEqual(track?.audioURL.absoluteString, audio.urls[0])
        XCTAssertEqual(track?.fallbacks.map(\.absoluteString), [audio.urls[1]])
        XCTAssertEqual(track?.duration, 3127)
        XCTAssertEqual(track?.artworkURL?.absoluteString, "https://img/c.jpg")
    }

    // MARK: - Event shape

    func testEpisodeCarriesEveryCopyAndAnImeta() {
        let t = PodcastEventBuilder.episode(.init(title: "E", audio: audio, publishedAt: 5, guid: "g"))
        XCTAssertEqual(t.tags.filter { $0.first == "audio" }.map { $0[1] }, audio.urls)
        let imeta = t.tags.first { $0.first == "imeta" }
        XCTAssertEqual(imeta, ["imeta", "url \(audio.urls[0])", "m audio/mp4", "x \(sha)", "size 48211933",
                               "duration 3127", "fallback \(audio.urls[1])"])
    }

    func testShowNamesTheOwnerAsHostAndKeepsItsGuid() {
        let t = PodcastEventBuilder.show(show)
        XCTAssertTrue(t.tags.contains(["p", owner, "host"]))
        XCTAssertTrue(t.tags.contains(["i", "podcast:guid:show-guid"]))
        XCTAssertTrue(t.tags.contains(["k", "podcast:guid"]))
        XCTAssertEqual(t.content, "")
    }

    func testOwnerListKeepsShowsAlreadyThere() {
        XCTAssertEqual(PodcastEventBuilder.adding(showKey, to: [key("7"), showKey.uppercased()]), [key("7"), showKey])
    }

    func testShowServerListHasOnlyPublicServers() {
        let t = PodcastEventBuilder.serverList(["https://blossom.primal.net/", "fipsmesh://abc", "http://192.168.1.5:3355",
                                                "https://mac.local", "https://100.101.1.2", "https://blossom.primal.net"])
        XCTAssertEqual(t.tags, [["server", "https://blossom.primal.net"]])
    }

    // MARK: - Plan

    func testOnlyAPublicServerLetsTheEventOut() {
        XCTAssertFalse(AudioPublishPlan.canPublish(["a": .failed("x"), "b": .sending]))
        XCTAssertTrue(AudioPublishPlan.canPublish(["a": .failed("x"), "b": .done("https://b/x")]))
        let rows: [String: AudioPublishPlan.Status] = ["a": .done("https://a/1"), "b": .failed("x"), "c": .done("https://c/1")]
        XCTAssertEqual(AudioPublishPlan.hostedURLs(order: ["c", "b", "a"], rows: rows), ["https://c/1", "https://a/1"])
    }

    func testVaultCapAndMime() {
        XCTAssertNil(AudioPublishPlan.vaultSkip(size: AudioPublishPlan.vaultCap))
        XCTAssertNotNil(AudioPublishPlan.vaultSkip(size: AudioPublishPlan.vaultCap + 1))
        XCTAssertEqual(AudioPublishPlan.mime(forExtension: "M4A"), "audio/mp4")
        XCTAssertEqual(AudioPublishPlan.mime(forExtension: "mp3"), "audio/mpeg")
        XCTAssertNil(AudioPublishPlan.mime(forExtension: "mov"))
    }
}
