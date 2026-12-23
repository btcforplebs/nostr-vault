import XCTest
@testable import MediaLogic

/// Saving an album changes only what was edited (lost work, A4): each song
/// keeps its lyrics, artist, cover, genres and tags the app doesn't know.
final class AlbumSongEditTests: XCTestCase {
    private let details = AlbumPlan.Details(title: "LP", artist: "Loge", image: "https://i/lp.jpg", genre: "techno")
    private let one: [[String]] = [
        ["d", "a"], ["title", "One"], ["artist", "Loge"], ["album", "LP"], ["image", "https://i/lp.jpg"],
        ["url", "https://a/1.mp3"], ["track_number", "1/2"], ["t", "techno"], ["t", "live"],
        ["zap", "pk", "", "1"], ["alt", "Song: One by Loge"], ["client", "gruuv"], ["explicit", "true", "x"],
    ]
    private let two: [[String]] = [
        ["d", "b"], ["title", "Two"], ["artist", "Loge feat. Ana"], ["album", "LP"], ["cover", "https://i/two.jpg"],
        ["url", "https://a/2.mp3"], ["track_number", "2/2"], ["t", "ambient"], ["alt", "Listen on gruuv"],
    ]

    private var opened: AlbumPlan.Opened {
        .init(details: details, tracks: [.existing(d: "a", title: "One", tags: one, content: "lyrics one\n"),
                                         .existing(d: "b", title: "Two", tags: two, content: "lyrics two")])
    }

    private func save(_ d: AlbumPlan.Details, _ tracks: [AlbumTrackDraft]? = nil) throws -> [AudioEventTemplate] {
        try XCTUnwrap(AlbumPlan.templates(d, tracks: tracks ?? opened.tracks, opened: opened))
    }

    private func swap(_ tags: [[String]], _ old: [String], _ new: [String]) -> [[String]] {
        tags.map { $0 == old ? new : $0 }
    }

    func testRenamingTheAlbumChangesOnlyTheAlbumTag() throws {
        var d = details
        d.title = "LP (Deluxe)"
        let out = try save(d)
        XCTAssertEqual(out.map(\.content), ["lyrics one\n", "lyrics two"])
        XCTAssertEqual(out[0].tags, swap(one, ["album", "LP"], ["album", "LP (Deluxe)"]))
        XCTAssertEqual(out[1].tags, swap(two, ["album", "LP"], ["album", "LP (Deluxe)"]))
    }

    func testSavingWithNothingChangedSendsNothing() throws {
        XCTAssertEqual(try save(details), [])
    }

    func testAlbumFieldsLeaveASongsOwnValuesAlone() throws {
        let d = AlbumPlan.Details(title: "LP", artist: "Logen", image: "https://i/new.jpg", genre: "House")
        let out = try save(d)
        XCTAssertEqual(out.count, 1, "song two has its own artist, cover and genre")
        var want = swap(one, ["artist", "Loge"], ["artist", "Logen"])
        want = swap(want, ["image", "https://i/lp.jpg"], ["image", "https://i/new.jpg"])
        want = swap(want, ["t", "techno"], ["t", "house"])
        want = swap(want, ["alt", "Song: One by Loge"], ["alt", "Song: One by Logen"])
        XCTAssertEqual(out[0].tags, want)
        XCTAssertEqual(out[0].content, "lyrics one\n")
    }

    func testClearingAFieldRemovesOnlyThatValue() throws {
        var d = details
        d.genre = ""
        let out = try save(d)
        XCTAssertEqual(out.map(\.tags), [one.filter { $0 != ["t", "techno"] }])
    }

    func testAFieldTheAlbumNeverHadGoesToSongsWithoutOne() throws {
        let bare = AlbumTrackDraft.existing(d: "c", title: "Three", tags: [["d", "c"], ["title", "Three"], ["album", "LP"]],
                                            content: "words")
        let from = AlbumPlan.Opened(details: .init(title: "LP"), tracks: [bare])
        let out = try XCTUnwrap(AlbumPlan.templates(details, tracks: [bare], opened: from))
        XCTAssertEqual(out[0].tags, bare.original! + [["artist", "Loge"], ["image", "https://i/lp.jpg"], ["t", "techno"]])
        XCTAssertEqual(out[0].content, "words")
    }

    func testRenamingASongTouchesThatSongOnly() throws {
        var tracks = opened.tracks
        tracks[1].title = "Two (Live)"
        let out = try save(details, tracks)
        XCTAssertEqual(out.map(\.tags), [swap(two, ["title", "Two"], ["title", "Two (Live)"])])
    }

    // MARK: - A song changed elsewhere while the form was open

    /// Another device renamed song one, set its artist, wrote new lyrics and added a tag.
    private var newerOne: [[String]] {
        var t = swap(one, ["title", "One"], ["title", "One (Remaster)"])
        t = swap(t, ["artist", "Loge"], ["artist", "Loge & Bo"])
        return t + [["mood", "calm"]]
    }

    private func saveAfterReread(_ d: AlbumPlan.Details, _ tracks: [AlbumTrackDraft],
                                 _ latest: [String: AlbumSong]) throws -> [AudioEventTemplate] {
        try save(d, AlbumPlan.rereading(tracks, latest: latest))
    }

    func testAnEditGoesOnTheNewestCopy() throws {
        var d = details
        d.title = "LP2"
        d.artist = "Logen"
        let out = try saveAfterReread(d, opened.tracks, ["a": .init(tags: newerOne, content: "newer lyrics")])
        XCTAssertEqual(out[0].tags, swap(newerOne, ["album", "LP"], ["album", "LP2"]))
        XCTAssertEqual(out[0].content, "newer lyrics")
        XCTAssertEqual(out[1].tags, swap(two, ["album", "LP"], ["album", "LP2"]), "not read again: the copy the form had")
        XCTAssertEqual(out[1].content, "lyrics two")
    }

    func testYourOwnTitleEditStillWins() throws {
        var tracks = opened.tracks
        tracks[0].title = "Uno"
        let out = try saveAfterReread(details, tracks, ["a": .init(tags: newerOne, content: "newer lyrics")])
        XCTAssertEqual(out.map(\.tags), [swap(newerOne, ["title", "One (Remaster)"], ["title", "Uno"])])
    }

    func testASongMovedToAnotherAlbumStaysThere() throws {
        var d = details
        d.title = "LP2"
        let moved = swap(two, ["album", "LP"], ["album", "Singles"])
        let out = try saveAfterReread(d, opened.tracks, ["b": .init(tags: moved, content: "lyrics two")])
        XCTAssertEqual(out.map { $0.tags[0] }, [["d", "a"]])
    }

    func testTryingAgainAfterItLandedSendsNothingTwice() throws {
        var d = details
        d.artist = "Logen"
        let sent = try save(d)
        let out = try saveAfterReread(d, opened.tracks, ["a": .init(tags: sent[0].tags, content: sent[0].content)])
        XCTAssertEqual(out, [])
    }

    func testReorderChangesOnlyTrackNumbers() throws {
        let out = try save(details, opened.tracks.reversed())
        XCTAssertEqual(out[0].tags, two.filter { $0.first != "track_number" } + [["track_number", "1"]])
        XCTAssertEqual(out[1].tags, one.filter { $0.first != "track_number" } + [["track_number", "2"]])
        XCTAssertEqual(out.map(\.content), ["lyrics two", "lyrics one\n"])
    }

    // MARK: - Tapping Save again after only some songs went out

    private func tags(_ album: String, _ artist: String, _ song: [[String]]) -> [[String]] {
        var t = swap(swap(song, ["album", "LP"], ["album", album]), ["artist", "Loge"], ["artist", artist])
        t = swap(t, ["alt", "Song: One by Loge"], ["alt", "Song: One by \(artist)"])
        return t
    }

    /// Saves `d`, of which only song one goes out, then saves `next` with the newest copies read again.
    private func again(_ d: AlbumPlan.Details, _ tracks: [AlbumTrackDraft]? = nil, landed: Set<String> = ["a"],
                       then next: AlbumPlan.Details, _ nextTracks: [AlbumTrackDraft]? = nil,
                       latest: ([[String]]) -> [[String]] = { $0 }) throws -> [AudioEventTemplate] {
        var o = opened
        let tracks = tracks ?? o.tracks
        let first = try XCTUnwrap(AlbumPlan.templates(d, tracks: tracks, opened: o))
        o.stopped(first, landed: landed, details: d, tracks: tracks)
        let one = try XCTUnwrap(first.first { $0.tags[0] == ["d", "a"] })
        let read = AlbumPlan.rereading(nextTracks ?? tracks, latest: ["a": .init(tags: latest(one.tags), content: one.content)])
        return try XCTUnwrap(AlbumPlan.templates(next, tracks: read, opened: o))
    }

    private let second = AlbumPlan.Details(title: "LP2", artist: "Logen", image: "https://i/lp.jpg", genre: "house")

    func testAThirdValueReachesTheSongThatWentOut() throws {
        var next = second
        next.title = "LP3"
        next.artist = "Logan"
        next.genre = ""
        let want = tags("LP3", "Logan", one).filter { $0 != ["t", "techno"] }
        for landed in [["a"], []] as [Set<String>] {
            let out = try again(second, landed: landed, then: next)
            XCTAssertEqual(out.map(\.tags), [want, tags("LP3", "Logan", two)])
            XCTAssertEqual(out.map(\.content), ["lyrics one\n", "lyrics two"])
        }
    }

    func testPuttingAFieldBackReachesTheSongThatWentOut() throws {
        XCTAssertEqual(try again(second, then: details).map(\.tags), [one])
        var cleared = details
        cleared.genre = ""
        XCTAssertEqual(try again(cleared, then: details).map(\.tags), [one])
    }

    func testTheSameSaveAgainSendsOnlyTheRest() throws {
        XCTAssertEqual(try again(second, then: second).map(\.tags), [tags("LP2", "Logen", two)])
    }

    func testASongTitleAndTheOrderCanBePutBack() throws {
        var tracks = Array(opened.tracks.reversed())
        tracks[1].title = "Uno"
        XCTAssertEqual(try again(details, tracks, then: details, opened.tracks).map(\.tags), [one])
    }

    func testAThirdValueGoesOnASongChangedElsewhereAfterItWentOut() throws {
        var next = second
        next.title = "LP3"
        next.artist = "Logan"
        let out = try again(second, then: next) { $0 + [["mood", "calm"]] }
        XCTAssertEqual(out[0].tags, swap(tags("LP3", "Logan", one), ["t", "techno"], ["t", "house"]) + [["mood", "calm"]])
    }

    func testAThirdTryStillStartsFromTheFirstCopy() throws {
        var o = opened, tracks = opened.tracks
        for title in ["LP2", "LP3", "LP4"] {
            var d = details
            d.title = title
            let out = try XCTUnwrap(AlbumPlan.templates(d, tracks: tracks, opened: o))
            XCTAssertEqual(out.map(\.tags), [tags(title, "Loge", one), tags(title, "Loge", two)])
            o.stopped(out, landed: ["a"], details: d, tracks: tracks)
            tracks = AlbumPlan.rereading(tracks, latest: ["a": .init(tags: out[0].tags, content: out[0].content)])
        }
        XCTAssertEqual(AlbumPlan.templates(details, tracks: tracks, opened: o)?.map(\.tags), [one])
    }
}
