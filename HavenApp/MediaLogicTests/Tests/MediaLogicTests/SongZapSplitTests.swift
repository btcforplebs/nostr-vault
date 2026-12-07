import XCTest
@testable import MediaLogic

final class SongZapSplitTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)
    private typealias R = SongZapSplit.Recipient

    func testNoTagsMeansTheSignerGetsItAll() {
        let r = SongZapSplit.recipients(tags: [["title", "x"]], author: a.uppercased())
        XCTAssertEqual(r, [R(pubkey: a, relay: nil, weight: 1)])
        XCTAssertFalse(SongZapSplit.isSplit(r, author: a))
        XCTAssertEqual(SongZapSplit.tags(r, author: a), [], "no tags written for the signer alone")
    }

    func testWeightsRelaysAndRepeats() {
        let tags = [["zap", b, "wss://r.example.com", "3"], ["zap", c.uppercased(), "", "1"], ["zap", b, "", "1"],
                    ["zap", "nothex", "", "5"], ["zap", a, "", "0"]]
        let r = SongZapSplit.recipients(tags: tags, author: a)
        XCTAssertEqual(r, [R(pubkey: b, relay: "wss://r.example.com", weight: 4), R(pubkey: c, relay: nil, weight: 1)],
                       "repeat adds weight, bad pubkey and zero weight dropped")
        XCTAssertTrue(SongZapSplit.isSplit(r, author: a))
    }

    func testUnweightedTagsDropWhenOthersHaveWeightsElseEqual() {
        XCTAssertEqual(SongZapSplit.recipients(tags: [["zap", b, "", "2"], ["zap", c]], author: a).map(\.pubkey), [b])
        XCTAssertEqual(SongZapSplit.recipients(tags: [["zap", b], ["zap", c, "wss://x.example.com"]], author: a)
                        .map(\.weight), [1, 1])
    }

    func testSharesSumToTheAmountByLargestRemainder() {
        let r = [R(pubkey: a, weight: 1), R(pubkey: b, weight: 1), R(pubkey: c, weight: 1)]
        XCTAssertEqual(SongZapSplit.shares(r, total: 100).map(\.sats), [34, 33, 33])
        let w = [R(pubkey: a, weight: 3), R(pubkey: b, weight: 1)]
        XCTAssertEqual(SongZapSplit.shares(w, total: 21).map(\.sats), [16, 5])
        XCTAssertEqual(SongZapSplit.shares(r, total: 2).map(\.sats), [1, 1, 0], "under 1 sat stays 0")
        XCTAssertEqual(SongZapSplit.shares(r, total: 0).map(\.sats), [0, 0, 0])
        XCTAssertEqual(SongZapSplit.percent(w[0], of: w), 75)
    }

    func testTagsRoundTripThroughTheSongBuilder() {
        let r = [R(pubkey: a, weight: 1), R(pubkey: b, relay: "wss://r.example.com", weight: 2)]
        let zap = SongZapSplit.tags(r, author: a)
        XCTAssertEqual(zap, [["zap", a, "", "1"], ["zap", b, "wss://r.example.com", "2"]])
        let audio = PublishedAudio(urls: ["https://cdn.example.com/s.mp3"], mime: "audio/mpeg", sha256: "ab", size: 1, duration: 10)
        let song = MusicTrackBuilder.song(.init(d: "d1", title: "T", artist: nil, album: nil, image: nil,
                                                audio: audio, zapTags: zap))
        let track = NostrTrack.parse(kind: song.kind, eventId: "e", pubkey: a, createdAt: 1, tags: song.tags,
                                     content: song.content)
        XCTAssertEqual(track.map { SongZapSplit.recipients(tags: $0.zapTags, author: a) }, r)
    }

    func testEditReplacesSplitsOnlyWhenTheFormSetsThem() {
        let original = [["d", "d1"], ["title", "T"], ["url", "https://cdn.example.com/s.mp3"], ["zap", b, "", "1"]]
        let kept = MusicTrackBuilder.edited(tags: original, fields: .init(title: "T2"))
        XCTAssertTrue(kept.tags.contains(["zap", b, "", "1"]), "the Album form doesn't touch splits")
        let cleared = MusicTrackBuilder.edited(tags: original, fields: .init(title: "T2", zapTags: []))
        XCTAssertFalse(cleared.tags.contains { $0.first == "zap" })
        let changed = MusicTrackBuilder.edited(tags: original, fields: .init(title: "T2", zapTags: [["zap", c, "", "2"]]))
        XCTAssertEqual(changed.tags.filter { $0.first == "zap" }, [["zap", c, "", "2"]])
    }
}
