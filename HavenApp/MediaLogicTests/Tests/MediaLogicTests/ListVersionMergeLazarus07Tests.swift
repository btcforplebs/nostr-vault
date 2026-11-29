import XCTest
@testable import MediaLogic

/// List backups › Merge against the Lazarus 0.7 review
/// (RESEARCH/NV_LAZARUS_07_GAPS_2026_11_29.md, Logen 2026-11-29). Twin of web
/// `list-merge-lazarus-07.test.mjs` and Android `ListMergeLazarus07Test.kt`:
///  2  an unread private part at H or N keeps the entry out, on short and relay lists too
///  4A the list now keeps its form; only entries coming back go private
///  3A no 10050 (single-version restore); 10006 counted like follows and mutes
final class ListVersionMergeLazarus07Tests: XCTestCase {
    private var serial = 0

    private func p(_ n: Int) -> String { let h = String(n, radix: 16); return String(repeating: "0", count: 64 - h.count) + h }
    private func v(_ kind: Int, _ tags: [[String]], at: Int64, content: String = "") -> ListVersion {
        serial += 1
        return ListVersion(id: String(format: "%064d", serial), pubkey: "me", kind: kind, createdAt: at, tags: tags, content: content)
    }
    private func enc(_ tags: [[String]]) -> String {
        "enc:" + String(data: try! JSONSerialization.data(withJSONObject: tags), encoding: .utf8)!
    }
    private func open(_ x: ListVersion) async -> ListVersionMerge.Opened {
        await ListVersionMerge.open(x, decrypt: { c in
            guard c.hasPrefix("enc:") else { throw NSError(domain: "test", code: 1) }
            return String(c.dropFirst(4))
        })
    }
    private func mutes(_ ns: [Int]) -> [[String]] { ns.map { ["p", p($0)] } }
    private func relays(_ ns: [Int]) -> [[String]] { ns.map { ["relay", "wss://r\($0).example"] } }

    func testItem2ShortListUnreadNextStaysOut() async {
        let h = await open(v(10000, mutes(Array(1...5)), at: 10))
        let n = await open(v(10000, mutes(Array(1...4)), at: 20, content: "garbage"))
        let cur = await open(v(10000, mutes(Array(1...4)), at: 30))
        let r = ListVersionMerge.build(current: cur, picked: [h], all: [cur, n, h]).first { $0.tag[1] == p(5) }!
        XCTAssertEqual(r.status, .unsure); XCTAssertFalse(r.ticked)
    }

    func testItem2RelayListUnreadHOrNStaysOut() async {
        let h = await open(v(10007, relays(Array(1...3)), at: 10))
        let n = await open(v(10007, relays(Array(2...3)), at: 20, content: "garbage"))
        let cur = await open(v(10007, relays(Array(2...3)), at: 30))
        let r = ListVersionMerge.build(current: cur, picked: [h], all: [cur, n, h]).first { $0.tag[1] == "wss://r1.example" }!
        XCTAssertEqual(r.status, .unsure); XCTAssertFalse(r.ticked)
        let h2 = await open(v(10007, relays(Array(1...3)), at: 10, content: "garbage"))
        let cur2 = await open(v(10007, relays(Array(2...3)), at: 20))
        let r2 = ListVersionMerge.build(current: cur2, picked: [h2], all: [cur2, h2]).first { $0.tag[1] == "wss://r1.example" }!
        XCTAssertEqual(r2.status, .unsure); XCTAssertFalse(r2.ticked)
        // Both read: still back, ticked.
        let h3 = await open(v(10007, relays(Array(1...3)), at: 10))
        let cur3 = await open(v(10007, relays(Array(2...3)), at: 20))
        let r3 = ListVersionMerge.build(current: cur3, picked: [h3], all: [cur3, h3]).first { $0.tag[1] == "wss://r1.example" }!
        XCTAssertTrue(r3.ticked)
    }

    func testItem4ACurrentKeepsItsForm() async {
        let old = await open(v(10000, [["p", p(2)]], at: 10, content: enc([["p", p(1)]])))
        let cur = await open(v(10000, [["p", p(1)]], at: 20, content: enc([["p", p(2)]])))
        let rows = ListVersionMerge.build(current: cur, picked: [old], all: [cur, old])
        XCTAssertFalse(rows.first { $0.tag[1] == p(1) }!.isPrivate)
        XCTAssertTrue(rows.first { $0.tag[1] == p(2) }!.isPrivate)
        let out = ListVersionMerge.tags(rows, current: cur)
        XCTAssertEqual(out.tags, [["p", p(1)]]); XCTAssertEqual(out.privateTags, [["p", p(2)]])
    }

    func testItem4AReturningPrivateInAnyVersionComesBackPrivate() async {
        let v1 = await open(v(10000, mutes([1, 5]), at: 10))
        let v2 = await open(v(10000, mutes([1]), at: 20, content: enc(mutes([5]))))
        let cur = await open(v(10000, [], at: 30))
        let rows = ListVersionMerge.build(current: cur, picked: [v1], all: [cur, v2, v1])
        XCTAssertTrue(rows.first { $0.tag[1] == p(5) }!.isPrivate)
    }

    func testItem3AMergeKinds() {
        XCTAssertFalse(ListVersionMerge.canMerge(10050))
        XCTAssertFalse(ListVersionMerge.canMerge(10002))
        for k in [3, 10000, 10003, 10006, 10063, 10007, 10015, 10001, 10004, 10030] {
            XCTAssertTrue(ListVersionMerge.canMerge(k), "\(k) merges")
        }
    }

    func testItem3ABlockedRelaysCountLikeMutes() async {
        let h = await open(v(10006, relays(Array(1...12)), at: 10))
        let cur = await open(v(10006, relays(Array(2...12)), at: 20))
        let r = ListVersionMerge.build(current: cur, picked: [h], all: [cur, h]).first { $0.tag[1] == "wss://r1.example" }!
        XCTAssertEqual(r.status, .removed); XCTAssertFalse(r.ticked)
        // Under 10 still comes back ticked (the under-10 rule is unchanged).
        let s1 = await open(v(10006, relays(Array(1...4)), at: 10))
        let s2 = await open(v(10006, relays(Array(2...4)), at: 20))
        let s = ListVersionMerge.build(current: s2, picked: [s1], all: [s2, s1]).first { $0.tag[1] == "wss://r1.example" }!
        XCTAssertTrue(s.ticked)
    }
}
