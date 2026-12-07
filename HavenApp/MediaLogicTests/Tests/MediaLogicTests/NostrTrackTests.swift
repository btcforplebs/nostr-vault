import XCTest
@testable import MediaLogic

/// Audio plan B3: songs posted on Nostr, parsed from the tags real clients
/// write (samples from relay.btcforplebs.com, relay.wavlake.com and
/// relay.primal.net, 2026-12-01), and the relays each author is read from.
final class NostrTrackTests: XCTestCase {
    private let blossom: [[String]] = [
        ["d", "count-me-incorrectly-66b2b0bf783599cc"], ["artist", "Chaoticka"],
        ["url", "https://blossom.primal.net/66b2b0bf783599cc4e61abd4a277fcb89594001b12bd3444a802dc99e9b25b16.mp3"],
        ["format", "audio/mpeg"], ["image", "https://blossom.primal.net/a58f.png"], ["duration", "178"],
        ["imeta", "url https://blossom.primal.net/66b2b0bf783599cc4e61abd4a277fcb89594001b12bd3444a802dc99e9b25b16.mp3", "m audio/mpeg"],
        ["imeta", "url https://blossom.primal.net/a58f.png", "m image/png"],
        ["fallback", "https://cdn.nostrcheck.me/66b2b0bf783599cc4e61abd4a277fcb89594001b12bd3444a802dc99e9b25b16.mp3"],
        ["title", "Count Me Incorrectly"],
    ]

    private func parse(_ tags: [[String]], kind: Int = 36787, created: Int = 100, id: String = "e1",
                       pubkey: String = "AB") -> NostrTrack? {
        NostrTrack.parse(kind: kind, eventId: id, pubkey: pubkey, createdAt: created, tags: tags, content: "")
    }

    func testBlossomSong() throws {
        let track = try XCTUnwrap(parse(blossom))
        XCTAssertEqual(track.title, "Count Me Incorrectly")
        XCTAssertEqual(track.artist, "Chaoticka")
        XCTAssertEqual(track.audioURL.host, "blossom.primal.net")
        XCTAssertEqual(track.fallbacks.map(\.host), ["cdn.nostrcheck.me"], "the image imeta is not a fallback")
        XCTAssertEqual(track.artworkURL?.absoluteString, "https://blossom.primal.net/a58f.png")
        XCTAssertEqual(track.duration, 178)
        XCTAssertEqual(track.address, "36787:ab:count-me-incorrectly-66b2b0bf783599cc")
        XCTAssertNil(track.wavlakeID)
        XCTAssertFalse(track.isPreview)
    }

    func testPaywalledWavlakeSongIsAPreviewWithItsPage() throws {
        let track = try XCTUnwrap(parse([
            ["d", "D6880D49-8480-48c3-a729-08ebd4dfbee1"], ["title", "Let It Land"], ["duration", "227"],
            ["access_mode", "paywall"], ["preview_duration", "40"],
            ["url", "https://stream.wavlake.com/v1/audio/d6880d49-8480-48c3-a729-08ebd4dfbee1?preview=true"],
            ["audio", "https://stream.wavlake.com/v1/audio/d6880d49-8480-48c3-a729-08ebd4dfbee1", "audio/mpeg", "256"],
            ["artist", "Liberthea Anadara"], ["album", "Let It Land"], ["client", "wavlake"],
            ["alt", "Music track: Let It Land by Liberthea Anadara. Full song: https://wavlake.com/track/naddr1qvzq"],
        ]))
        XCTAssertTrue(track.isPreview)
        XCTAssertEqual(track.audioURL.query, "preview=true", "never the full stream behind the paywall")
        XCTAssertEqual(track.pageURL?.absoluteString, "https://wavlake.com/track/naddr1qvzq")
        XCTAssertEqual(track.wavlakeID, "d6880d49-8480-48c3-a729-08ebd4dfbee1")
        XCTAssertEqual(track.album, "Let It Land")
    }

    func testZapstrTrackWithDurationInMilliseconds() throws {
        let track = try XCTUnwrap(parse([
            ["d", "nova-track-121"], ["title", "The Last Will"], ["artist", "NOVA"],
            ["media", "https://renaissancemachine.ai/music/the-last-will.mp3"],
            ["url", "https://renaissancemachine.ai/music/the-last-will.mp3"],
            ["cover", "https://renaissancemachine.ai/music/cover.jpg"], ["duration", "179775"],
        ], kind: 31337))
        XCTAssertEqual(track.duration, 180)
        XCTAssertEqual(track.fallbacks, [], "the same link twice is one link")
        XCTAssertEqual(track.artworkURL?.lastPathComponent, "cover.jpg")
    }

    func testNotSongsAreDropped() {
        // A 31337 reused for something else (write canaries, peer records).
        XCTAssertNil(parse([["d", "b988fec8d6ea6199"]], kind: 31337))
        XCTAssertNil(parse([["d", "x"], ["title", "Pic"], ["url", "https://e.com/a.jpg"]], kind: 31337))
        // No d, no title, no web link.
        XCTAssertNil(parse(blossom.filter { $0[0] != "d" }))
        XCTAssertNil(parse(blossom.filter { $0[0] != "title" }))
        XCTAssertNil(parse([["d", "x"], ["title", "T"], ["url", "ipfs://abc.mp3"]]))
        // Voice notes (1808) are not read as songs.
        XCTAssertNil(parse([["url", "https://audio.nostr.build/b5.m4a"], ["subject", "Audio Note"]], kind: 1808))
    }

    func testDurationForms() {
        XCTAssertEqual(NostrTrack.seconds("84.5"), 85)
        XCTAssertEqual(NostrTrack.seconds("3600"), 3600)
        XCTAssertEqual(NostrTrack.seconds("240000"), 240)
        XCTAssertNil(NostrTrack.seconds("0"))
        XCTAssertNil(NostrTrack.seconds("abc"))
    }

    func testNewestVersionOfEachAddressNewestFirst() throws {
        let old = try XCTUnwrap(parse(blossom, created: 100, id: "a"))
        var edited = blossom
        edited[edited.count - 1] = ["title", "Count Me In"]
        let new = try XCTUnwrap(parse(edited, created: 200, id: "b"))
        let other = try XCTUnwrap(parse([["d", "y"], ["title", "Y"], ["url", "https://e.com/y.mp3"]], created: 150, id: "c"))
        let latest = NostrTrack.latest([old, other, new])
        XCTAssertEqual(latest.map(\.title), ["Count Me In", "Y"])
    }

    func testSongsWavlakeAlreadyShowsAreDropped() throws {
        let wavlake = try XCTUnwrap(parse([["d", "ABC"], ["title", "W"], ["client", "wavlake"],
                                           ["url", "https://stream.wavlake.com/v1/audio/abc"]]))
        let own = try XCTUnwrap(parse(blossom))
        XCTAssertEqual(NostrTrack.removingWavlake([wavlake, own], ids: ["abc"]).map(\.title), ["Count Me Incorrectly"])
        XCTAssertEqual(NostrTrack.removingWavlake([wavlake, own], ids: []).count, 2)
    }

    // MARK: - Relays (each author's own)

    func testListedAuthorIsAskedOnlyOnItsOwnRelays() {
        let plan = NostrMusicRelayPlan.plan(
            authors: ["a", "b", "c"],
            writeRelays: ["a": ["wss://relay.btcforplebs.com"], "b": ["wss://relay.example.org"]],
            readRelays: ["wss://relay.btcforplebs.com", "wss://relay.primal.net"])
        XCTAssertEqual(plan["wss://relay.btcforplebs.com"], ["a", "c"])
        XCTAssertEqual(plan["wss://relay.primal.net"], ["c"], "only the author with no list yet")
        XCTAssertEqual(plan["wss://relay.example.org"], ["b"])
    }

    func testDownRelaysAreSkipped() {
        let plan = NostrMusicRelayPlan.plan(
            authors: ["a", "c"], writeRelays: ["a": ["wss://relay.example.org"]],
            readRelays: ["wss://relay.primal.net", "wss://down.example.com"],
            unreachableRelays: ["wss://down.example.com", "wss://relay.example.org"])
        // a's only relay is down, so a is read where an unlisted author is,
        // as the feed's outbox plan does.
        XCTAssertEqual(plan, ["wss://relay.primal.net": ["a", "c"]])
    }

    // A song posted from this app lands on our write relays, even when the
    // author's 10002 names others (BTCforPlebs, 2026-12-07: list = localhost +
    // nos.lol, song on primal + relay.btcforplebs).
    func testEveryAuthorIsAlsoAskedOnOurOwnRelays() {
        let plan = NostrMusicRelayPlan.plan(
            authors: ["a", "b"],
            writeRelays: ["a": ["ws://localhost:3355", "wss://relay.example.org"],
                          "b": ["wss://relay.example.org", "wss://relay.primal.net"]],
            readRelays: ["wss://relay.primal.net/"],
            ownRelays: ["ws://localhost:3355", "wss://relay.primal.net", "wss://relay.btcforplebs.com"])
        XCTAssertEqual(plan["wss://relay.btcforplebs.com"], ["a", "b"])
        XCTAssertEqual(plan["wss://relay.primal.net/"], ["a", "b"], "same relay under the read list's spelling")
        XCTAssertNil(plan["wss://relay.primal.net"])
        XCTAssertNil(plan["ws://localhost:3355"], "this device's relay is not a public relay")
        XCTAssertEqual(plan["wss://relay.example.org"], ["a"], "b is already reached on primal")
    }

    func testOwnRelaysSkipDownAndAreCapped() {
        let own = NostrMusicRelayPlan.ownAsked(
            ["wss://down.example.com", "wss://one.example.com", "wss://one.example.com/", "wss://two.example.com",
             "wss://three.example.com", "wss://four.example.com"],
            down: ["wss://down.example.com"])
        XCTAssertEqual(own, ["wss://one.example.com", "wss://two.example.com", "wss://three.example.com"])
    }

    func testNoOwnRelaysKeepsThePlan() {
        let before = NostrMusicRelayPlan.plan(authors: ["a"], writeRelays: ["a": ["wss://relay.example.org"]],
                                              readRelays: ["wss://relay.primal.net"])
        let after = NostrMusicRelayPlan.plan(authors: ["a"], writeRelays: ["a": ["wss://relay.example.org"]],
                                             readRelays: ["wss://relay.primal.net"], ownRelays: [])
        XCTAssertEqual(before, after)
    }

    // gruuv fit (RESEARCH NV_GRUUV_FIT_2026_12_05): soft deletes and album track order.
    func testSoftDeletedSongIsGoneEvenWithAnOlderLiveCopy() throws {
        let live = try XCTUnwrap(parse(blossom, created: 100, id: "a"))
        let gone = try XCTUnwrap(parse(blossom + [["deleted"]], created: 200, id: "b"))
        XCTAssertTrue(gone.deleted)
        XCTAssertTrue(NostrTrack.latest([live, gone]).isEmpty)
        XCTAssertTrue(NostrTrack.latest([gone, live]).isEmpty)
        XCTAssertEqual(NostrTrack.latest([live]).count, 1)
    }

    func testAlbumPlaysInTrackNumberOrderWhereItsNewestSongFalls() throws {
        func song(_ d: String, _ n: String, _ at: Int, extra: [[String]] = []) -> NostrTrack? {
            parse([["d", d], ["title", d], ["url", "https://e.com/\(d).mp3"], ["album", "Kid A"], ["track_number", n]] + extra,
                  created: at, id: d)
        }
        let lone = parse([["d", "solo"], ["title", "solo"], ["url", "https://e.com/s.mp3"]], created: 150, id: "solo")
        let songs = [song("t3", "3", 300), song("t1", "1/10", 100), song("t2", "2", 200), lone,
                     song("d2t1", "1", 50, extra: [["disc_number", "2"]])].compactMap { $0 }
        XCTAssertEqual(NostrTrack.latest(songs).map(\.d), ["t1", "t2", "t3", "d2t1", "solo"])
        XCTAssertEqual(song("x", "07/12", 1)?.trackNumber, 7)
        XCTAssertNil(song("y", "0", 1)?.trackNumber)
    }
}
