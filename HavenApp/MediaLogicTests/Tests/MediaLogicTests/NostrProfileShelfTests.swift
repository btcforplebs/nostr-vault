import XCTest
@testable import MediaLogic

/// The profile Music tab's Albums/Playlists shelf and Music pinned on the
/// profile bar (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 A+B), Apple
/// twin of web #3169.
final class NostrProfileShelfTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)

    private func song(_ d: String, by author: String? = nil) -> NostrTrack {
        NostrTrack.parse(kind: 36787, eventId: d, pubkey: author ?? me, createdAt: 1,
                         tags: [["d", d], ["title", d], ["url", "https://e.com/\(d).mp3"]], content: "")!
    }

    private func list(_ d: String, _ refs: [String], by author: String? = nil, created: Int = 10) -> NostrPlaylist {
        NostrPlaylist.parse(kind: 34139, eventId: d + String(created), pubkey: author ?? me, createdAt: created,
                            tags: [["d", d], ["title", d.uppercased()]] + refs.map { ["a", $0] }, content: "")!
    }

    private func ref(_ d: String, by author: String? = nil) -> String { "36787:\(author ?? me):\(d)" }

    func testAlbumsKeepListOrderAndDropMissingSongs() {
        let songs = [song("one"), song("two"), song("three")]
        let album = list("album", [ref("three"), ref("gone"), ref("one")])
        let shelf = NostrProfileShelf.build(lists: [album], songs: songs, pubkey: me)
        XCTAssertEqual(shelf.label, "Albums")
        XCTAssertEqual(shelf.albums.map(\.id), [album.address])
        XCTAssertEqual(shelf.albums[0].tracks.map(\.d), ["three", "one"])
    }

    func testAlbumTracksAreNumberedByTheirPlaceInTheList() {
        let songs = [song("one"), song("two"), song("three")]
        let album = list("album", [ref("three"), ref("gone"), ref("one"), ref("two")])
        let a = NostrProfileShelf.build(lists: [album], songs: songs, pubkey: me).albums[0]
        XCTAssertTrue(a.isAlbum)
        XCTAssertEqual(a.tracks.map(\.d), ["three", "one", "two"])
        XCTAssertEqual(a.numbers, [1, 3, 4], "a song that isn't loaded keeps its number; the rest aren't renumbered")
    }

    func testAPlaylistIsNotAnAlbum() {
        let songs = [song("one"), song("theirs", by: other)]
        let mixed = list("mix", [ref("theirs", by: other), ref("one")])
        let a = NostrProfileShelf.build(lists: [mixed], songs: songs, pubkey: me).albums[0]
        XCTAssertFalse(a.isAlbum, "anyone else's song makes it a playlist: drawn unnumbered")
        XCTAssertEqual(a.numbers, [2])
    }

    func testSomeoneElsesSongMakesItPlaylistsAndIsDropped() {
        let songs = [song("one"), song("theirs", by: other)]
        let mixed = list("mix", [ref("one"), ref("theirs", by: other)])
        let shelf = NostrProfileShelf.build(lists: [mixed], songs: songs, pubkey: me)
        XCTAssertEqual(shelf.label, "Playlists")
        XCTAssertEqual(shelf.albums[0].tracks.map(\.d), ["one"])
    }

    func testListsWithNoOwnSongsLeftAndOtherAuthorsListsAreHidden() {
        let songs = [song("one")]
        let empty = list("empty", [ref("gone")])
        let theirs = list("theirs", [ref("one")], by: other)
        let keep = list("keep", [ref("one")])
        let shelf = NostrProfileShelf.build(lists: [empty, theirs, keep], songs: songs, pubkey: me)
        XCTAssertEqual(shelf.albums.map(\.list.d), ["keep"])
        XCTAssertTrue(NostrProfileShelf.build(lists: [empty], songs: songs, pubkey: me).albums.isEmpty)
    }

    func testNewestVersionOfAListWins() {
        let songs = [song("one"), song("two")]
        let old = list("album", [ref("one")], created: 10)
        let new = list("album", [ref("two"), ref("one")], created: 20)
        let shelf = NostrProfileShelf.build(lists: [new, old], songs: songs, pubkey: me.uppercased())
        XCTAssertEqual(shelf.albums.count, 1)
        XCTAssertEqual(shelf.albums[0].tracks.map(\.d), ["two", "one"])
    }

    func testSongCount() {
        XCTAssertEqual(NostrProfileShelf.songCount(1), "1 song")
        XCTAssertEqual(NostrProfileShelf.songCount(4), "4 songs")
    }

    // ProfileSection is not in this package (it needs FeedMode); these mirror
    // its barKinds [.notes, .media, .music, .replies] and allCases order.
    private let pinned = ["notes", "media", "music", "replies"]
    private let base = ["notes", "media", "replies", "reposts", "tagged"]

    func testMusicPinnedThirdInFrontOfReplies() {
        let s = ProfileTabSplit.split(visible: base + ["music"], pinned: pinned)
        XCTAssertEqual(s.bar, ["notes", "media", "music"])
        XCTAssertEqual(s.more, ["replies", "reposts", "tagged"])
        let full = ProfileTabSplit.split(visible: base + ["articles", "music", "shop"], pinned: pinned)
        XCTAssertEqual(full.bar, ["notes", "media", "music"])
        XCTAssertEqual(full.more, ["replies", "reposts", "tagged", "articles", "shop"])
    }

    func testNoMusicKeepsTodaysBar() {
        let s = ProfileTabSplit.split(visible: base + ["articles"], pinned: pinned)
        XCTAssertEqual(s.bar, ["notes", "media", "replies"])
        XCTAssertFalse(s.more.contains("music"))
    }
}
