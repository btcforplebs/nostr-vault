import XCTest
@testable import MediaLogic

/// gruuv fit item 4 (RESEARCH NV_GRUUV_FIT_2026_12_05): kind 34139 playlists,
/// from a live gruuv sample (relay.primal.net, 2026-12-06).
final class NostrPlaylistTests: XCTestCase {
    private let artist = "3f11abb2e235da2d4dda5d6deb2f123173476a745a3ca56895a1d0f632a42f40"
    private var acid: [[String]] {
        [["d", "acid-alert-1765801046831"], ["title", "Acid Alert"],
         ["description", "Sethy Bowoy gives us his brand new “Acid Alert”."], ["alt", "Playlist: Acid Alert"],
         ["t", "gruuv"], ["image", "https://media.basspistol.com/sethybowoy.basspistol.com/a.jpg"],
         ["a", "36787:\(artist):acid-alert-1765799903158-0"], ["a", "36787:\(artist):acid-ocean-1765799903908-2"],
         ["a", "36787:\(artist.uppercased()):acid-alert-1765799903158-0"], ["a", "30023:\(artist):an-article"],
         ["a", "36787:short:x"]]
    }

    private func parse(_ tags: [[String]], created: Int = 100, id: String = "p1", content: String = "") -> NostrPlaylist? {
        NostrPlaylist.parse(kind: 34139, eventId: id, pubkey: artist, createdAt: created, tags: tags, content: content)
    }

    private func song(_ d: String) -> NostrTrack? {
        NostrTrack.parse(kind: 36787, eventId: d, pubkey: artist, createdAt: 1,
                         tags: [["d", d], ["title", d], ["url", "https://e.com/\(d).mp3"]], content: "")
    }

    func testGruuvPlaylist() throws {
        let list = try XCTUnwrap(parse(acid))
        XCTAssertEqual(list.title, "Acid Alert")
        XCTAssertEqual(list.summary, "Sethy Bowoy gives us his brand new “Acid Alert”.")
        XCTAssertEqual(list.imageURL?.host, "media.basspistol.com")
        XCTAssertEqual(list.refs, ["36787:\(artist):acid-alert-1765799903158-0", "36787:\(artist):acid-ocean-1765799903908-2"],
                       "songs only, once each, in order")
        XCTAssertEqual(list.address, "34139:\(artist):acid-alert-1765801046831")
        XCTAssertNil(NostrPlaylist.parse(kind: 30004, eventId: "x", pubkey: artist, createdAt: 1, tags: acid, content: ""))
    }

    func testSongsInPlaylistOrderAndWhatIsMissing() throws {
        let list = try XCTUnwrap(parse(acid))
        let ocean = try XCTUnwrap(song("acid-ocean-1765799903908-2"))
        let alert = try XCTUnwrap(song("acid-alert-1765799903158-0"))
        XCTAssertEqual(list.songs(in: [ocean, alert]).map(\.d), [alert.d, ocean.d])
        XCTAssertEqual(list.missing(from: [ocean]), [artist: ["acid-alert-1765799903158-0"]])
    }

    func testDeletedEmptyAndOlderVersions() throws {
        let live = try XCTUnwrap(parse(acid, created: 100, id: "a"))
        let gone = try XCTUnwrap(parse([["d", "acid-alert-1765801046831"], ["deleted"]], created: 200, id: "b"))
        XCTAssertTrue(NostrPlaylist.latest([live, gone]).isEmpty, "a soft delete wins over an older live copy")
        let renamed = try XCTUnwrap(parse(acid.map { $0[0] == "title" ? ["title", "Acid Alert EP"] : $0 }, created: 300, id: "c"))
        XCTAssertEqual(NostrPlaylist.latest([live, renamed]).map(\.title), ["Acid Alert EP"])
        let empty = try XCTUnwrap(parse([["d", "e"], ["title", "Nothing yet"]]))
        let untitled = try XCTUnwrap(parse(acid.filter { $0[0] != "title" }.map { $0[0] == "d" ? ["d", "u"] : $0 }))
        XCTAssertTrue(NostrPlaylist.latest([empty, untitled]).isEmpty)
        XCTAssertEqual(parse([["d", "n"], ["name", "Named"], ["a", "31337:\(artist):z"]], content: "notes")?.summary, "notes")
    }
}
