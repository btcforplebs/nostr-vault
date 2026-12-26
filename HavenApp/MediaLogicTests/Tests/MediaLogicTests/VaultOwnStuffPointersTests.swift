import XCTest
@testable import MediaLogic

/// Search audit 2 (old likes) and Vault search over every account.
final class VaultOwnStuffPointersTests: XCTestCase {
    private struct Item { let id: String; let at: Int64 }

    /// A store as haven-go's: newest first, `limit` at most.
    private func answer(_ store: [Item], until: Int64?, limit: Int = LocalRelaySearchPlan.pageLimit) -> [Item] {
        Array(store.filter { $0.at <= until ?? .max }.sorted { $0.at > $1.at }.prefix(limit))
    }

    private func readAll(_ stores: [[Item]]) async -> (ids: Set<String>, reads: Int) {
        var reads = 0
        let all = await VaultOwnStuff.everyPage(id: \.id, createdAt: \.at) { until in
            reads += 1
            return stores.flatMap { answer($0, until: until) }
        }
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "each once")
        return (Set(all.map(\.id)), reads)
    }

    func testEveryLikeIsRead() async {
        let store = (0..<4321).map { Item(id: "\($0)", at: Int64($0)) }
        let read = await readAll([store])
        XCTAssertEqual(read.ids.count, 4321)
        XCTAssertEqual(read.reads, 5)
    }

    func testAFewLikesTakeOneRead() async {
        let read = await readAll([(0..<30).map { Item(id: "\($0)", at: Int64($0)) }])
        XCTAssertEqual(read.ids.count, 30)
        XCTAssertEqual(read.reads, 1)
    }

    /// The Vault read answers the outbox and the inbox together: a few very
    /// old ones in the inbox must not skip the outbox's middle.
    func testTwoStoresInOneAnswerSkipNothing() async {
        let outbox = (0..<3000).map { Item(id: "o\($0)", at: Int64(10_000 + $0)) }
        let inbox = [Item(id: "i1", at: 5), Item(id: "i2", at: 6)]
        let read = await readAll([outbox, inbox])
        XCTAssertEqual(read.ids.count, 3002)
        let busy = (0..<2500).map { Item(id: "b\($0)", at: Int64(50_000 + $0)) }
        let both = await readAll([outbox, busy])
        XCTAssertEqual(both.ids.count, 5500)
    }

    /// More than a page in one second ends, and goes on to what is older.
    func testAFullSecondDoesNotStopTheWalk() async {
        let same = (0..<1500).map { Item(id: "s\($0)", at: 900) }
        let older = (0..<200).map { Item(id: "o\($0)", at: Int64($0)) }
        let read = await readAll([same + older])
        XCTAssertTrue(read.ids.isSuperset(of: older.map(\.id)))
    }

    private let me = String(repeating: "1", count: 64), other = String(repeating: "2", count: 64)
    private let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)

    private func like(_ id: String, by pubkey: String, at: Int64) -> VaultOwnStuff.Pointer {
        .init(id: "\(pubkey)\(at)", pubkey: pubkey, createdAt: at, kind: 7, tags: [["e", id]], content: "+")
    }

    func testEachNoteKnowsWhoLikedIt() {
        let stranger = String(repeating: "9", count: 64)
        let found = VaultOwnStuff.targets(of: [like(a, by: me, at: 1), like(b, by: me, at: 5), like(a, by: other, at: 9),
                                               like(a, by: me, at: 3), like(b, by: stranger, at: 7)],
                                          accounts: [me, other])
        XCTAssertEqual(found.wanted, [me: [b, a], other: [a]])
        XCTAssertEqual(found.givers, [a: [me, other], b: [me]])
    }

    func testACarriedRepostNeedsNoRead() {
        let json = #"{"id":"\#(a)","pubkey":"\#(b)","created_at":17,"kind":1,"tags":[],"content":"hi","sig":"x"}"#
        let found = VaultOwnStuff.targets(of: [.init(id: "r", pubkey: other.uppercased(), createdAt: 1, kind: 6,
                                                     tags: [["e", a]], content: json)], accounts: [me, other])
        XCTAssertEqual(found.carried.map(\.id), [a])
        XCTAssertTrue(found.wanted.isEmpty)
        XCTAssertEqual(found.givers, [a: [other]])
    }

    func testARowSaysWhoWroteOrLikedIt() {
        XCTAssertEqual(VaultOwnStuff.accounts(author: "ME", givers: ["c"], among: ["c", "me", "x"]), ["c", "me"])
        XCTAssertEqual(VaultOwnStuff.accounts(author: "z", givers: ["x"], among: ["c", "me", "x"]), ["x"])
    }

    /// Blocked by the account in use: never shown. Blocked by another one:
    /// hidden only where it is that account's.
    func testBlocksOfEachAccount() {
        XCTAssertTrue(VaultOwnStuff.isHidden(accounts: ["x"], active: "me") { $0 == "me" })
        XCTAssertTrue(VaultOwnStuff.isHidden(accounts: ["x"], active: "me") { $0 == "x" })
        XCTAssertFalse(VaultOwnStuff.isHidden(accounts: ["x", "c"], active: "me") { $0 == "x" })
        XCTAssertFalse(VaultOwnStuff.isHidden(accounts: [], active: "me") { $0 == "x" })
    }

    func testOnlyMissingNotesAreFetchedAndNotOverAndOver() {
        let now = Date(timeIntervalSince1970: 10_000)
        let ids = ["held", "recent", "long", "new1", "new2"]
        let asked = ["recent": now.addingTimeInterval(-60), "long": now.addingTimeInterval(-700)]
        XCTAssertEqual(VaultOwnStuff.toFetch(ids, held: ["held"], askedAt: asked, now: now), ["new1", "new2", "long"])
        XCTAssertEqual(VaultOwnStuff.toFetch(ids, held: ["held"], askedAt: asked, now: now, cap: 1), ["new1"])
        XCTAssertEqual(VaultOwnStuff.chunks([1, 2, 3, 4, 5], of: 2), [[1, 2], [3, 4], [5]])
    }

    /// A bookmark moved to the private part on another device: the newer list
    /// doesn't show it, so read relays never get its id.
    func testABookmarkANewerListDoesNotShowIsNotAskedFor() {
        let old: [BookmarkList.Entry] = [.event("moved"), .event("stays"), .address("30023:a:moved"), .address("30023:a:stays")]
        let newer = BookmarkList.entries([["a", "30023:a:stays"], ["e", "stays"], ["e", "added"]])
        let ask = VaultOwnStuff.toAsk(liked: ["like"], bookmarked: old, newer: newer)
        XCTAssertEqual(ask.ids, ["like", "added", "stays"])
        XCTAssertEqual(ask.articles, [.address("30023:a:stays")])
        // Everything made private.
        let none = VaultOwnStuff.toAsk(liked: ["like"], bookmarked: old, newer: [])
        XCTAssertEqual(none.ids, ["like"])
        XCTAssertEqual(none.articles, [])
    }

    func testALikedNoteIsAskedForWhateverTheListSays() {
        XCTAssertEqual(VaultOwnStuff.toAsk(liked: ["both"], bookmarked: [.event("both")], newer: []).ids, ["both"])
    }

    func testWithNoNewerListTheOneHereCounts() {
        let ask = VaultOwnStuff.toAsk(liked: ["like"], bookmarked: [.event("b"), .address("30023:a:d")], newer: nil)
        XCTAssertEqual(ask.ids, ["like", "b"])
        XCTAssertEqual(ask.articles, [.address("30023:a:d")])
    }

    /// Made private while the first notes were loading: the next request
    /// leaves it out, and the ones after it still go.
    func testABookmarkMadePrivateMidwayIsNotInTheNextRequest() {
        var lists = VaultOwnStuff.NewestLists()
        let here: [BookmarkList.Entry] = [.event("b1"), .event("moved"), .event("b2"), .address("30023:a:moved"), .address("30023:a:stays")]
        func ask() -> (ids: [String], articles: [BookmarkList.Entry]) {
            VaultOwnStuff.toAsk(liked: ["like"], bookmarked: here, newer: lists.newer(for: "me", than: 10))
        }
        var notes = ask().ids[...]
        var articles = ask().articles[...]
        XCTAssertEqual(VaultOwnStuff.nextToAsk(&notes, of: 2, allowed: Set(ask().ids)), ["like", "b1"])
        lists.keep(pubkey: "ME", createdAt: 20, tags: [["a", "30023:a:stays"], ["e", "b2"], ["e", "b1"]])
        XCTAssertEqual(VaultOwnStuff.nextToAsk(&notes, of: 2, allowed: Set(ask().ids)), ["b2"])
        XCTAssertNil(VaultOwnStuff.nextToAsk(&notes, of: 2, allowed: Set(ask().ids)))
        XCTAssertEqual(VaultOwnStuff.nextToAsk(&articles, of: 9, allowed: Set(ask().articles)), [.address("30023:a:stays")])
    }

    /// After an account switch relays answer with only the old list: the
    /// newer one seen before still counts.
    func testAnOlderListDoesNotReplaceTheNewestSeen() {
        var lists = VaultOwnStuff.NewestLists()
        lists.keep(pubkey: "me", createdAt: 20, tags: [["e", "stays"]])
        lists.keep(pubkey: "me", createdAt: 10, tags: [["e", "stays"], ["e", "moved"]])
        lists.keep(pubkey: "other", createdAt: 30, tags: [["e", "theirs"]])
        XCTAssertEqual(lists.newer(for: "me", than: 10), [.event("stays")])
        XCTAssertNil(lists.newer(for: "me", than: 20))
        XCTAssertNil(lists.newer(for: "nobody", than: nil))
    }
}
