import XCTest
@testable import MediaLogic

/// The second round of a quote lookup (2026-11-27): the quote's only hint,
/// nostr.mom, was down, and the note sat only on nostr-02.yakihonne.com, 7th
/// of 9 in its author's kind 10002. The app asked neither.
final class QuoteFetchRelaysTests: XCTestCase {
    private let id = "ea788c3024ec939c190704befe94272d326daffb555b306d226ef849ecfe2f26"
    private let author = "3252715543f6e43be086465129b030d47d76cf8cead4798e48864563c3375083"

    private func nevent(relays: [String]) -> String {
        var tlv = Bech32.encodeTLV(type: 0, data: Data(hex: id))
        for r in relays { tlv += Bech32.encodeTLV(type: 1, data: Data(r.utf8)) }
        tlv += Bech32.encodeTLV(type: 2, data: Data(hex: author))
        return Bech32.encode(hrp: "nevent", data: tlv)!
    }

    private let authorList = [
        "wss://relay.damus.io", "wss://nos.lol", "wss://relay.primal.net", "wss://nostr.wine",
        "wss://relay.snort.social", "wss://nostr.land", "wss://nostr-02.yakihonne.com",
        "wss://relay.nostr.band", "wss://purplepag.es",
    ]

    func testReadsTheNeventHintAndAuthor() {
        let content = "look nostr:\(nevent(relays: ["wss://nostr.mom"]))"
        XCTAssertEqual(QuoteFetchRelays.hints(for: id, in: content), ["wss://nostr.mom"])
        XCTAssertEqual(QuoteFetchRelays.author(for: id, in: content), author)
    }

    func testHintOfAnotherNoteIsNotUsed() {
        let content = "nostr:\(nevent(relays: ["wss://nostr.mom"]))"
        XCTAssertEqual(QuoteFetchRelays.hints(for: String(repeating: "ab", count: 32), in: content), [])
    }

    func testReachesTheSeventhOfNineWriteRelays() {
        let out = QuoteFetchRelays.relays(hints: ["wss://nostr.mom"], authorWrite: authorList,
                                          asked: ["wss://relay.damus.io/", "WSS://nos.lol"])
        XCTAssertEqual(out.first, "wss://nostr.mom")
        XCTAssertTrue(out.contains("wss://nostr-02.yakihonne.com"))
        XCTAssertFalse(out.contains("wss://relay.damus.io"), "already asked")
        XCTAssertFalse(out.contains("wss://nos.lol"), "already asked, other case")
    }

    func testCapsTheAuthorRelaysAtEight() {
        let many = (1...12).map { "wss://r\($0).example.com" }
        let out = QuoteFetchRelays.relays(hints: [], authorWrite: many, asked: [])
        XCTAssertEqual(out, Array(many.prefix(8)))
    }

    func testSkipsLoopbackAndLanHints() {
        let out = QuoteFetchRelays.relays(hints: ["ws://127.0.0.1:3355", "ws://localhost:4869", "ws://192.168.1.5:7777"],
                                          authorWrite: nil, asked: [])
        XCTAssertEqual(out, [])
    }

    // MARK: - A note opened by nevent (Logen 97b6186e, 2026-11-29)

    /// The real case: Kitty_Kawasaki's note, hinted at poster.place, which
    /// doesn't have it (nor primal, btcforplebs); it sits on relay.bnos.space
    /// and soloco.nl, the 1st and 3rd of the author's write relays. The 2nd
    /// is the author's own ws://localhost:4869, which must never be dialled.
    private let kittyNevent = "nevent1qgsx9rmlmwyvmhg5wfhwftwtngdvm23ttl38699v7a8mly77ln4zdjcprpmhxue69uhhqmmnw3jhytnsd3skxef0wfjkccteqqsfdzvfpw89xj0ve4agerv82hcvnarhm6xtvv74wpv40v8mj4up50gf3pe4v"
    /// Their kind 10002 write side, in list order (nostrsigil is read-only and left out).
    private let kittyWrite = [
        "wss://relay.bnos.space/", "ws://localhost:4869/", "wss://soloco.nl/", "wss://nostr.twinkle.lol/",
        "wss://nostr.data.haus/", "wss://relay.noswhere.com/", "wss://purplepag.es/",
    ]

    func testPastedNeventGivesItsIdAuthorAndHint() {
        let n = QuoteFetchRelays.nevent("nostr:" + kittyNevent)
        XCTAssertEqual(n?.id, "9689890b8e5349eccd7a8c8d8755f0c9f477de8cb633d5705957b0fb95781a3d")
        XCTAssertEqual(n?.author, "628f7fdb88cddd14726ee4adcb9a1acdaa2b5fe27d14acf74fbf93defcea26cb")
        XCTAssertEqual(n?.hints, ["wss://poster.place/relay"])
        XCTAssertNil(QuoteFetchRelays.nevent("note1abc"))
    }

    func testLookupReachesTheAuthorsRelaysAndSkipsLocalhost() {
        let first = QuoteFetchRelays.lookupOutbox(kittyWrite, pass: 0)
        XCTAssertEqual(first, ["wss://relay.bnos.space/", "wss://soloco.nl/", "wss://nostr.twinkle.lol/"],
                       "3 at a time, ws://localhost skipped, the holders asked on the first pass")
        let retry = QuoteFetchRelays.lookupOutbox(kittyWrite, pass: 1)
        XCTAssertEqual(retry.count, 6)
        XCTAssertFalse(retry.contains { $0.contains("localhost") })
    }

    func testOthersListsDropLoopbackLanAndPlainWs() {
        XCTAssertEqual(QuoteFetchRelays.publicRelays([
            "ws://localhost:4869", "wss://127.0.0.1:7777", "wss://192.168.1.4", "wss://box.local",
            "ws://relay.example.com", "wss://relay.bnos.space",
        ]), ["wss://relay.bnos.space"])
        let quoted = QuoteFetchRelays.relays(hints: [], authorWrite: kittyWrite, asked: [])
        XCTAssertFalse(quoted.contains { $0.hasPrefix("ws://") }, "quote cards skip ws:// too")
    }
}

private extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            bytes.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        self = Data(bytes)
    }
}
