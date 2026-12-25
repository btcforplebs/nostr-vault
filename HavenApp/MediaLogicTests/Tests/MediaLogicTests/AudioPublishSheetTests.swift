import XCTest
@testable import MediaLogic

/// The Audio sheet (UX plan items 3-5): album tracks, edits with the same
/// `d`, and the Yours list.
final class AudioPublishSheetTests: XCTestCase {
    private let owner = String(repeating: "1", count: 64)
    private let other = String(repeating: "2", count: 64)
    private let sha = String(repeating: "ab", count: 32)

    private func audio(_ n: Int) -> PublishedAudio {
        PublishedAudio(urls: ["https://a.example/\(sha)\(n).mp3", "https://b.example/\(sha)\(n).mp3"],
                       mime: "audio/mpeg", sha256: sha, size: 1000, duration: 180 + n)
    }

    private func done(_ d: String, _ title: String, _ n: Int) -> AlbumTrackDraft {
        var t = AlbumTrackDraft.new(d: d, title: title)
        t.upload = .done(audio(n))
        return t
    }

    private func parse(_ t: AudioEventTemplate, id: String, by pubkey: String? = nil, at: Int = 1) -> NostrTrack? {
        NostrTrack.parse(kind: t.kind, eventId: id, pubkey: pubkey ?? owner, createdAt: at, tags: t.tags, content: t.content)
    }

    // MARK: - Song

    func testSongWritesTrackNumberAndReadsItBack() {
        var song = MusicTrackBuilder.Song(d: "s", title: "One", artist: "A", album: "LP", image: nil, audio: audio(1),
                                          notes: "words")
        song.trackNumber = 3
        let track = parse(MusicTrackBuilder.song(song), id: "e1")
        XCTAssertEqual(track?.trackNumber, 3)
        XCTAssertEqual(track?.notes, "words")
    }

    func testSongWithoutTrackNumberKeepsTheOldTagOrder() {
        let song = MusicTrackBuilder.Song(d: "s", title: "One", artist: "A", album: nil, image: nil, audio: audio(1),
                                          genres: ["Techno"])
        let names = MusicTrackBuilder.song(song).tags.map { $0[0] }
        XCTAssertEqual(names, ["d", "title", "artist", "url", "imeta", "fallback", "duration", "t", "alt"])
    }

    func testEditKeepsDAudioAndForeignTagsAndReplacesFields() {
        let song = MusicTrackBuilder.Song(d: "keep-d", title: "Old", artist: "A", album: "LP", image: "https://i/1.jpg",
                                          audio: audio(1), genres: ["house"], notes: "old notes")
        var original = MusicTrackBuilder.song(song).tags
        original.append(["client", "someapp"])
        let edit = MusicTrackBuilder.edited(tags: original, fields: .init(title: "New", artist: nil, album: "LP2",
                                                                         genres: ["techno"], notes: "new notes",
                                                                         trackNumber: 2))
        XCTAssertEqual(edit.tags.first, ["d", "keep-d"])
        XCTAssertTrue(edit.tags.contains(["client", "someapp"]))
        XCTAssertFalse(edit.tags.contains { $0.first == "artist" })
        XCTAssertFalse(edit.tags.contains { $0.first == "image" })
        XCTAssertEqual(edit.tags.filter { $0.first == "t" }, [["t", "techno"]])
        XCTAssertEqual(edit.content, "new notes")
        let track = parse(edit, id: "e2")
        XCTAssertEqual(track?.title, "New")
        XCTAssertEqual(track?.album, "LP2")
        XCTAssertEqual(track?.trackNumber, 2)
        XCTAssertEqual(track?.audioURL.absoluteString, audio(1).urls[0])
        XCTAssertEqual(track?.d, "keep-d")
    }

    func testTwoFilesPickedForASongMakeAnAlbum() {
        XCTAssertEqual(AudioPublishKind.forPick(count: 2, current: .song), .album)
        XCTAssertEqual(AudioPublishKind.forPick(count: 1, current: .song), .song)
        XCTAssertEqual(AudioPublishKind.forPick(count: 3, current: .episode), .episode)
    }

    // MARK: - Album

    func testAlbumPublishesOneSongPerTrackInShownOrder() throws {
        let details = AlbumPlan.Details(title: " Night LP ", artist: "Loge", image: "https://i/c.jpg", genre: "Techno")
        let tracks = [done("d1", "Intro", 1), done("d2", "Drive", 2)]
        let templates = try XCTUnwrap(AlbumPlan.templates(details, tracks: tracks))
        let parsed = templates.enumerated().compactMap { parse($1, id: "e\($0)") }
        XCTAssertEqual(parsed.map(\.title), ["Intro", "Drive"])
        XCTAssertEqual(parsed.map(\.trackNumber), [1, 2])
        XCTAssertEqual(Set(parsed.compactMap(\.album)), ["Night LP"])
        XCTAssertEqual(parsed.map(\.d), ["d1", "d2"])
        XCTAssertEqual(parsed.map { $0.artworkURL?.absoluteString }, ["https://i/c.jpg", "https://i/c.jpg"])
        XCTAssertFalse(templates.contains { $0.kind != 36787 }, "no album event of its own")
    }

    func testNothingGoesOutWhileATrackIsNotReady() {
        let details = AlbumPlan.Details(title: "LP")
        var failed = AlbumTrackDraft.new(d: "d3", title: "Three")
        failed.upload = .failed("refused")
        XCTAssertEqual(AlbumPlan.problem(details, tracks: [done("d1", "One", 1), AlbumTrackDraft.new(title: "Two")]),
                       "Track 2 is still uploading.")
        XCTAssertNil(AlbumPlan.templates(details, tracks: [done("d1", "One", 1), failed]))
        XCTAssertEqual(AlbumPlan.problem(.init(), tracks: [done("d1", "One", 1)]), "Name the album.")
        XCTAssertEqual(AlbumPlan.problem(details, tracks: []), "Add at least one track.")
        XCTAssertEqual(AlbumPlan.problem(details, tracks: [done("d1", " ", 1)]), "Track 1 needs a title.")
    }

    func testReorderRenumbers() throws {
        let tracks = [done("a", "A", 1), done("b", "B", 2), done("c", "C", 3)]
        XCTAssertEqual(AlbumPlan.move(tracks, index: 1, by: -1).map(\.id), ["b", "a", "c"])
        XCTAssertEqual(AlbumPlan.move(tracks, index: 0, by: -1).map(\.id), ["a", "b", "c"])
        let moved = AlbumPlan.move(tracks, index: 2, by: -1)
        let parsed = try XCTUnwrap(AlbumPlan.templates(.init(title: "LP"), tracks: moved)).enumerated()
            .compactMap { parse($1, id: "e\($0)") }
        XCTAssertEqual(parsed.map(\.d), ["a", "c", "b"])
        XCTAssertEqual(parsed.map(\.trackNumber), [1, 2, 3])
    }

    func testAlbumEditKeepsEachSongsDAndListsRemovedOnes() throws {
        let before = [done("a", "A", 1), done("b", "B", 2)].enumerated().map { i, t -> AlbumTrackDraft in
            var s = MusicTrackBuilder.Song(d: t.id, title: t.title, artist: nil, album: "LP", image: nil, audio: audio(i))
            s.trackNumber = i + 1
            return .existing(d: t.id, title: t.title, tags: MusicTrackBuilder.song(s).tags, content: "")
        }
        let after = [before[1], done("new", "New", 9)]
        XCTAssertEqual(AlbumPlan.removed(before: before, after: after), ["a"])
        let parsed = try XCTUnwrap(AlbumPlan.templates(.init(title: "LP (Deluxe)"), tracks: after)).enumerated()
            .compactMap { parse($1, id: "e\($0)") }
        XCTAssertEqual(parsed.map(\.d), ["b", "new"])
        XCTAssertEqual(parsed.map(\.trackNumber), [1, 2])
        XCTAssertEqual(Set(parsed.compactMap(\.album)), ["LP (Deluxe)"])
        XCTAssertEqual(parsed[0].audioURL.absoluteString, audio(1).urls[0], "an edit keeps the file")
    }

    // MARK: - Yours

    func testYoursGroupsAlbumsAndKeepsOnlyYourNewestSongs() throws {
        func song(_ d: String, _ title: String, album: String? = nil, n: Int? = nil, at: Int, by: String? = nil,
                  id: String) -> NostrTrack {
            var s = MusicTrackBuilder.Song(d: d, title: title, artist: nil, album: album, image: nil, audio: audio(1))
            s.trackNumber = n
            return parse(MusicTrackBuilder.song(s), id: id, by: by, at: at)!
        }
        let tracks = [
            song("x", "Single old", at: 1, id: "1"),
            song("x", "Single", at: 5, id: "2"),
            song("t2", "Two", album: "LP", n: 2, at: 3, id: "3"),
            song("t1", "One", album: "lp ", n: 1, at: 4, id: "4"),
            song("y", "Theirs", at: 9, by: other, id: "5"),
            song("z", "Gone", at: 8, id: "6"),
            song("solo", "Loose", album: "Lonely", at: 2, id: "7"),
        ]
        let removed: Set<String> = ["36787:\(owner):z"]
        let items = OwnAudioGrouping.items(tracks, owner: owner.uppercased(), removed: removed)
        XCTAssertEqual(items.map(\.id), ["song:36787:\(owner):x", "album:lp", "song:36787:\(owner):solo"])
        guard case .album(let album) = items[1] else { return XCTFail("album") }
        XCTAssertEqual(album.tracks.map(\.title), ["One", "Two"])
        XCTAssertEqual(album.title, "lp", "the newest song names the album")
        guard case .song(let single) = items[0] else { return XCTFail("single") }
        XCTAssertEqual(single.title, "Single")
    }

    func testRemovalNamesTheEventAndTheAddress() throws {
        let s = MusicTrackBuilder.Song(d: "d", title: "T", artist: nil, album: nil, image: nil, audio: audio(1))
        let t = try XCTUnwrap(parse(MusicTrackBuilder.song(s), id: "eid"))
        XCTAssertEqual(OwnAudioGrouping.deletionTags(t), [["e", "eid"], ["a", "36787:\(owner):d"], ["k", "36787"]])
    }
}
