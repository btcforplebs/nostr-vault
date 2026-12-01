import XCTest
@testable import MediaLogic

/// Audio plan B7: comments and likes on songs and podcast items. Pure tag
/// and tally rules only: nothing here signs or posts.
final class AudioCommentsTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }
    private lazy var me = key("0")
    private lazy var follow = key("1")
    private lazy var hop2 = key("2")
    private lazy var stranger = key("3")
    private lazy var artist = key("a")
    private lazy var blockedKey = key("5")

    private var web: WebGate.Web {
        WebGate.Web(own: [me], web: [follow], loose: [hop2], blocked: [blockedKey])
    }

    private lazy var address = "36787:\(artist):song-1"
    private lazy var track = AudioCommentTarget(trackAddress: address)!
    private let episode = AudioCommentTarget.podcast(.episode("https://show.example/ep/1/"), hint: "https://fountain.fm/episode/x")
    private let episodeValue = "podcast:item:guid:https://show.example/ep/1/"

    private var serial = 0
    private func ev(_ kind: Int, by pubkey: String, at t: Int64 = 1_000, tags: [[String]],
                    content: String = "nice", id: String? = nil) -> PodcastDiscoveryEvent {
        serial += 1
        return PodcastDiscoveryEvent(id: id ?? "ev\(serial)", pubkey: pubkey, createdAt: t,
                                     kind: kind, tags: tags, content: content)
    }

    // MARK: Target

    func testTrackAddressMustBeKindHexKeyAndD() {
        XCTAssertNotNil(AudioCommentTarget(trackAddress: address))
        XCTAssertNil(AudioCommentTarget(trackAddress: "36787:\(artist)"))
        XCTAssertNil(AudioCommentTarget(trackAddress: "36787:nothex:song"))
        XCTAssertNil(AudioCommentTarget(trackAddress: "x:\(artist):song"))
        XCTAssertNil(AudioCommentTarget(trackAddress: "36787:\(artist):"))
        // A `d` may itself hold colons.
        XCTAssertEqual(AudioCommentTarget(trackAddress: "36787:\(artist):a:b")?.value, "36787:\(artist):a:b")
        XCTAssertEqual(track.author, artist)
        XCTAssertEqual(track.kindValue, "36787")
    }

    func testFiltersReadNotesOnlyForPodcasts() {
        let t = track.filters()
        XCTAssertEqual(t[0]["kinds"] as? [Int], [1111, 7, 17])
        XCTAssertEqual(t[0]["#a"] as? [String], [address])
        XCTAssertEqual(t[1]["#A"] as? [String], [address])
        let p = episode.filters()
        XCTAssertEqual(p[0]["kinds"] as? [Int], [1, 1111, 7, 17])
        XCTAssertEqual(p[0]["#i"] as? [String], [episodeValue])
        XCTAssertEqual(p[1]["kinds"] as? [Int], [1111])
        XCTAssertEqual(p[1]["#I"] as? [String], [episodeValue])
    }

    // MARK: Tags we write (NIP-22, NIP-25)

    func testTopLevelEpisodeCommentTags() {
        XCTAssertEqual(episode.commentTags(relayHint: "wss://r"), [
            ["I", episodeValue, "https://fountain.fm/episode/x"], ["K", "podcast:item:guid"],
            ["i", episodeValue, "https://fountain.fm/episode/x"], ["k", "podcast:item:guid"],
        ])
    }

    func testTopLevelTrackCommentTags() {
        XCTAssertEqual(track.commentTags(relayHint: "wss://r"), [
            ["A", address, "wss://r"], ["K", "36787"], ["P", artist],
            ["a", address, "wss://r"], ["k", "36787"], ["p", artist],
        ])
    }

    func testReplyKeepsRootAndNamesParentComment() {
        let parent = AudioComment(id: "c1", pubkey: follow, kind: 1, content: "hi", createdAt: 1, parentId: nil)
        XCTAssertEqual(episode.commentTags(replyingTo: parent, relayHint: "wss://r"), [
            ["I", episodeValue, "https://fountain.fm/episode/x"], ["K", "podcast:item:guid"],
            ["e", "c1", "wss://r", follow], ["k", "1"], ["p", follow],
        ])
    }

    func testLikeKindsAndTags() {
        XCTAssertEqual(track.likeKind, 7)
        XCTAssertEqual(track.likeTags(), [["a", address], ["p", artist], ["k", "36787"]])
        XCTAssertEqual(episode.likeKind, 17)
        XCTAssertEqual(episode.likeTags(), [["i", episodeValue, "https://fountain.fm/episode/x"], ["k", "podcast:item:guid"]])
    }

    // MARK: Tally

    private func epComment(by pk: String, at t: Int64 = 1_000, id: String? = nil, content: String = "nice") -> PodcastDiscoveryEvent {
        ev(1111, by: pk, at: t, tags: episode.commentTags(), content: content, id: id)
    }

    func testOnlyWebAndHop2PassTheGate() {
        let tally = AudioComments.tally([
            epComment(by: follow), epComment(by: hop2), epComment(by: stranger), epComment(by: blockedKey),
            epComment(by: me),
        ], for: episode, in: web)
        XCTAssertEqual(Set(tally.comments.map(\.pubkey)), [follow, hop2, me])
    }

    func testLikesCountPeopleAndSkipDislikesAndOtherItems() {
        let tally = AudioComments.tally([
            ev(17, by: follow, tags: episode.likeTags(), content: "+"),
            ev(17, by: follow, tags: episode.likeTags(), content: "🔥"),
            ev(7, by: hop2, tags: episode.likeTags(), content: "❤️"),
            ev(17, by: me, tags: episode.likeTags(), content: "-"),
            ev(17, by: me, tags: [["i", "podcast:item:guid:other"], ["k", "podcast:item:guid"]]),
        ], for: episode, in: web)
        XCTAssertEqual(tally.likers, [follow, hop2])
    }

    func testFountainKind1CountsForEpisodesNotTracks() {
        let note = ev(1, by: follow, tags: [["i", episodeValue], ["k", "podcast:item:guid"], ["client", "Fountain"]])
        XCTAssertEqual(AudioComments.tally([note], for: episode, in: web).comments.count, 1)
        let trackNote = ev(1, by: follow, tags: [["a", address]])
        XCTAssertTrue(AudioComments.tally([trackNote], for: track, in: web).comments.isEmpty)
    }

    func testBoostBotsAndEmptyNotesAreDropped() {
        let bot = ev(1, by: follow, tags: [["i", episodeValue], ["client", "BoostMeBuddy"]])
        let empty = ev(1, by: follow, tags: [["i", episodeValue]], content: "  ")
        XCTAssertTrue(AudioComments.tally([bot, empty], for: episode, in: web).comments.isEmpty)
    }

    func testRepliesGroupUnderParentAndOrphansStayVisible() {
        let parent = AudioComment(id: "top", pubkey: follow, kind: 1111, content: "x", createdAt: 1_000, parentId: nil)
        let events = [
            epComment(by: follow, at: 1_000, id: "top"),
            ev(1111, by: hop2, at: 1_200, tags: episode.commentTags(replyingTo: parent), id: "r2"),
            ev(1111, by: me, at: 1_100, tags: episode.commentTags(replyingTo: parent), id: "r1"),
            ev(1111, by: hop2, at: 1_300, tags: [["I", episodeValue], ["e", "missing"], ["k", "1111"]], id: "orphan"),
        ]
        let tally = AudioComments.tally(events, for: episode, in: web)
        XCTAssertEqual(tally.comments.map(\.id), ["orphan", "top"])
        XCTAssertEqual(tally.replies["top"]?.map(\.id), ["r1", "r2"])
        XCTAssertEqual(tally.commentCount, 4)
    }

    func testFountainReplyUsesNIP10Marker() {
        let events = [
            ev(1, by: follow, at: 1_000, tags: [["i", episodeValue]], id: "root"),
            ev(1, by: hop2, at: 1_100, tags: [["i", episodeValue], ["e", "root", "", "reply"]], id: "rep"),
        ]
        let tally = AudioComments.tally(events, for: episode, in: web)
        XCTAssertEqual(tally.comments.map(\.id), ["root"])
        XCTAssertEqual(tally.replies["root"]?.map(\.id), ["rep"])
    }

    func testFutureDatedAndDuplicateEventsAreDropped() {
        let now = Date(timeIntervalSince1970: 10_000)
        let events = [
            epComment(by: follow, at: 9_000, id: "a"),
            epComment(by: follow, at: 9_000, id: "a"),
            epComment(by: follow, at: 99_000, id: "future"),
        ]
        XCTAssertEqual(AudioComments.tally(events, for: episode, in: web, now: now).comments.map(\.id), ["a"])
    }

    func testTrackCommentOnOtherAddressIsIgnored() {
        let other = AudioCommentTarget(trackAddress: "36787:\(artist):song-2")!
        let tally = AudioComments.tally([ev(1111, by: follow, tags: other.commentTags())], for: track, in: web)
        XCTAssertTrue(tally.comments.isEmpty)
    }
}
