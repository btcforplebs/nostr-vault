import XCTest
@testable import MediaLogic

final class PodcastBoostsTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }
    private lazy var henrik = key("1")
    private lazy var ana = key("2")
    private lazy var stranger = key("3")
    private lazy var fountain = key("b")
    private let now: Int64 = 2_000_000_000

    private var serial = 0

    /// A receipt as Fountain writes it: `P` = booster, the booster's signed
    /// 9734 in `description`, and the same `i`/`k` tags.
    private func receipt(by booster: String, episode: String? = "ep-1", show: String? = "show-1",
                         msats: Int? = 200_000, claimed: String? = nil, recipient: String? = nil,
                         receiptIDs: [String]? = nil, at t: Int64? = nil) -> PodcastDiscoveryEvent {
        serial += 1
        var idTags: [[String]] = []
        if let episode { idTags += [["k", "podcast:item:guid"], ["i", "podcast:item:guid:\(episode)", "https://fountain.fm/episode/\(episode)"]] }
        if let show { idTags += [["k", "podcast:guid"], ["i", "podcast:guid:\(show)", "https://fountain.fm/show/\(show)"]] }
        var requestTags: [[String]] = [["relays", "wss://relay.example"], ["p", recipient ?? fountain]] + idTags
        if let msats { requestTags.append(["amount", String(msats)]) }
        let request: [String: Any] = ["id": key("e"), "pubkey": booster, "created_at": 1_999_999_000, "kind": 9734,
                                      "tags": requestTags, "content": "", "sig": "sig"]
        let description = String(data: try! JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
        let receiptIdTags = receiptIDs.map { $0.map { ["i", $0] } } ?? idTags
        let tags: [[String]] = [["p", fountain], ["P", claimed ?? booster], ["description", description]] + receiptIdTags
        return PodcastDiscoveryEvent(id: "r\(serial)", pubkey: fountain, createdAt: t ?? now - 60,
                                     kind: 9735, tags: tags, content: "")
    }

    private func note(by pubkey: String, episode: String, show: String = "show-1", at t: Int64? = nil) -> PodcastDiscoveryEvent {
        serial += 1
        return PodcastDiscoveryEvent(id: "n\(serial)", pubkey: pubkey, createdAt: t ?? now - 120, kind: 1, tags: [
            ["i", "podcast:item:guid:\(episode)", "https://fountain.fm/episode/\(episode)"], ["k", "podcast:item:guid"],
            ["i", "podcast:guid:\(show)", "https://fountain.fm/show/\(show)"], ["k", "podcast:guid"],
        ], content: "Great one")
    }

    private func parse(_ e: PodcastDiscoveryEvent, valid: Bool = true) -> PodcastBoostReceipt? {
        PodcastBoostReceipt(e, verify: { _ in valid })
    }

    // MARK: - Receipts

    func testReceiptReadsBoosterSatsAndIDs() throws {
        let r = try XCTUnwrap(parse(receipt(by: henrik)))
        XCTAssertEqual(r.booster, henrik)
        XCTAssertEqual(r.sats, 200, "9734 amount is millisats")
        XCTAssertEqual(r.episode, .episode("ep-1"))
        XCTAssertEqual(r.show, .show("show-1"))
        XCTAssertEqual(r.hint, "https://fountain.fm/episode/ep-1")
    }

    func testForgedOrBadReceiptsDrop() {
        XCTAssertNil(parse(receipt(by: henrik), valid: false), "bad signature on the 9734")
        XCTAssertNil(parse(receipt(by: stranger, claimed: henrik)), "P claims a follow the request isn't from")
        XCTAssertNil(parse(receipt(by: henrik, recipient: henrik)), "a boost paid to yourself")
        XCTAssertNil(parse(receipt(by: henrik, receiptIDs: ["podcast:item:guid:other"])), "receipt swapped the episode")
        XCTAssertNil(parse(receipt(by: henrik, episode: nil, show: nil)), "names nothing")
    }

    func testURLStyleGUIDAndShowOnly() throws {
        let url = "https://bowlafterbowl.com/episodes/episode-470/"
        XCTAssertEqual(try XCTUnwrap(parse(receipt(by: henrik, episode: url))).episode, .episode(url))
        let showOnly = try XCTUnwrap(parse(receipt(by: henrik, episode: nil, msats: nil)))
        XCTAssertNil(showOnly.episode)
        XCTAssertEqual(showOnly.sats, 0)
    }

    // MARK: - Row

    func testJoinOrderAndFollowsOnly() {
        let follows: Set<String> = [henrik, ana]
        let receipts = [
            receipt(by: henrik, episode: "ep-1", msats: 100_000),
            receipt(by: ana, episode: "ep-2", msats: 5_000_000),
            receipt(by: stranger, episode: "ep-3", msats: 9_000_000),
        ].compactMap { parse($0) }
        // Ana's note on ep-1 joins Henrik's receipt: two people beat more sats.
        let notes = [note(by: ana, episode: "ep-1"), note(by: stranger, episode: "ep-3")]
        let rows = PodcastBoosts.build(receipts: receipts, notes: notes, now: now, isFollow: follows.contains)
        XCTAssertEqual(rows.map(\.podcastID), [.episode("ep-1"), .episode("ep-2")])
        XCTAssertEqual(rows[0].people.count, 2)
        XCTAssertEqual(rows[0].sats, 100, "notes add people, never sats")
        XCTAssertEqual(rows[0].showID, .show("show-1"))
        XCTAssertEqual(rows[1].sats, 5_000)
    }

    func testSamePersonTwiceCountsOnceAndWindow() {
        let receipts = [receipt(by: henrik), receipt(by: henrik)].compactMap { parse($0) }
        let old = [note(by: henrik, episode: "old", at: now - PodcastBoosts.window - 1)]
        let rows = PodcastBoosts.build(receipts: receipts, notes: old, now: now, isFollow: { _ in true })
        XCTAssertEqual(rows.count, 1, "a boost older than 30 days is out")
        XCTAssertEqual(rows[0].people, [henrik])
        XCTAssertEqual(rows[0].sats, 400)
    }

    func testLogensWording() {
        XCTAssertEqual(PodcastBoost.line(firstName: "Henrik", count: 1), "Boosted by Henrik")
        XCTAssertEqual(PodcastBoost.line(firstName: "Henrik", count: 3), "Boosted by Henrik + 2")
    }

    // MARK: - Resolve on the device

    private func feed(_ url: String, guid: String, items: [String]) -> PodcastFeed {
        var f = PodcastFeed(feedURL: url, title: "Show \(guid)")
        f.declaredGUID = guid
        f.episodes = items.map { PodcastEpisode(title: "Ep \($0)", guid: $0, enclosureURL: "https://a.example/\($0).mp3") }
        return f
    }

    func testResolvesEpisodeThenShowThenNothing() {
        let feeds = ["https://a.example/rss": feed("https://a.example/rss", guid: "show-1", items: ["ep-1"]),
                     "https://copy.example/rss": feed("https://copy.example/rss", guid: "show-9", items: ["ep-1", "ep-2"])]
        var boost = PodcastBoost(podcastID: .episode("ep-1"), showID: .show("show-1"))
        guard case .episode(let url, let ep, _) = PodcastBoostTarget.resolve(boost, feeds: feeds, nostrShows: []) else {
            return XCTFail("expected an episode")
        }
        XCTAssertEqual(url, "https://a.example/rss", "the show's own feed wins over a copy")
        XCTAssertEqual(ep.guid, "ep-1")

        boost = PodcastBoost(podcastID: .episode("ep-unknown"), showID: .show("show-1"))
        guard case .show(let showURL, _) = PodcastBoostTarget.resolve(boost, feeds: feeds, nostrShows: []) else {
            return XCTFail("expected the show")
        }
        XCTAssertEqual(showURL, "https://a.example/rss")

        boost = PodcastBoost(podcastID: .episode("nope"), showID: .show("nope"))
        XCTAssertEqual(PodcastBoostTarget.resolve(boost, feeds: feeds, nostrShows: []), .unresolved)
    }
}
