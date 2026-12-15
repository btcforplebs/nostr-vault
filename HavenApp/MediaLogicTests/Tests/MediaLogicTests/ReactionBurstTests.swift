import XCTest
@testable import MediaLogic

/// Emoji reactions in voice rooms and on livestreams (plan §5c): the same
/// cases as web test/reactions.test.mjs (#3302), with times in seconds.
final class ReactionBurstTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)
    private var n = 0

    private func r(_ from: String, _ emoji: String, _ at: TimeInterval? = nil, mine: Bool = false,
                   now: TimeInterval) -> ReactionBurst.Reaction {
        n += 1
        return ReactionBurst.Reaction(id: "r\(n)", from: from, emoji: emoji, at: at ?? now, mine: mine)
    }

    private func add(_ burst: inout ReactionBurst, _ from: String, _ emoji: String, at t: TimeInterval,
                     sent: TimeInterval? = nil, mine: Bool = false) -> Bool {
        burst.add(r(from, emoji, sent, mine: mine, now: t), now: t)
    }

    func testTheContractsNumbers() {
        XCTAssertEqual(ReactionBurst.senderMax, 5)
        XCTAssertEqual(ReactionBurst.senderWindow, 2)
        XCTAssertEqual(ReactionBurst.group, 3)
        XCTAssertEqual(ReactionBurst.maxBubbles, 4)
        XCTAssertEqual(ReactionBurst.backlog, 10)
        XCTAssertEqual(ReactionBurst.sendGap, 0.3)
        XCTAssertEqual(ReactionBurst.faces, 3)
        XCTAssertEqual(ReactionBurst.burstMax, 20)
        XCTAssertEqual(ReactionBurst.memoryMax, 2000)
        XCTAssertEqual(ReactionWire.roomTopic, "nostr.reaction")
        XCTAssertEqual(ReactionWire.maxRoomBytes, 4096)
        XCTAssertEqual(ReactionWire.streamLimit, 50)
        XCTAssertEqual(ReactionWire.streamSlack, 60)
    }

    func testOneEmojiOnly() {
        XCTAssertEqual(ReactionBurst.oneEmoji("🔥"), "🔥")
        XCTAssertEqual(ReactionBurst.oneEmoji("👍🏽"), "👍🏽", "a skin tone is one grapheme")
        XCTAssertEqual(ReactionBurst.oneEmoji("🏳️‍🌈"), "🏳️‍🌈")
        XCTAssertEqual(ReactionBurst.oneEmoji("❤️"), "❤️")
        XCTAssertEqual(ReactionBurst.oneEmoji("🇺🇸"), "🇺🇸")
        for bad in ["", "a", "🔥🔥", "<b>🔥</b>", "+", "1", "1️⃣", String(repeating: "🔥", count: 20)] {
            XCTAssertNil(ReactionBurst.oneEmoji(bad), bad)
        }
        XCTAssertNil(ReactionBurst.oneEmoji(nil))
    }

    func testDedupeById() {
        var burst = ReactionBurst()
        let x = r(a, "🔥", now: 0)
        XCTAssertTrue(burst.add(x, now: 0))
        XCTAssertFalse(burst.add(x, now: 0.01))
        XCTAssertEqual(burst.liveBubbles(at: 0.01)[0].count, 1)
    }

    func testPerSenderCap() {
        var burst = ReactionBurst()
        let took = [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6].map { add(&burst, a, "🔥", at: $0) }
        XCTAssertEqual(took, [true, true, true, true, true, false, false])
        XCTAssertTrue(add(&burst, b, "🔥", at: 0.7), "another person isn't held back")
        XCTAssertTrue(add(&burst, a, "🔥", at: 2.1), "the first one is out of the window")
    }

    func testSameEmojiIsOneBubbleWithTheFirstThreeFaces() {
        var burst = ReactionBurst()
        for (i, pk) in [a, b, c, String(repeating: "d", count: 64)].enumerated() {
            _ = add(&burst, pk, "🔥", at: TimeInterval(i))
        }
        let up = burst.liveBubbles(at: 3)
        XCTAssertEqual(up.count, 1)
        XCTAssertEqual(up[0].count, 4)
        XCTAssertEqual(up[0].faces, [a, b, c])
        XCTAssertEqual(burst.nextFade(at: 3), 6, "the last arrival at 3 s keeps it up until 6 s")
        XCTAssertEqual(burst.liveBubbles(at: 6).count, 0)
        XCTAssertNil(burst.nextFade(at: 6), "no timer once nothing is up")
        _ = add(&burst, a, "🔥", at: 7)
        XCTAssertEqual(burst.liveBubbles(at: 7)[0].count, 1, "after the fade, a new bubble")
    }

    func testAtMostFourBubbles() {
        var burst = ReactionBurst()
        _ = add(&burst, a, "🔥", at: 0); _ = add(&burst, b, "🔥", at: 0.01)
        _ = add(&burst, a, "😂", at: 0.02); _ = add(&burst, a, "👏", at: 0.03); _ = add(&burst, b, "❤️", at: 0.04)
        _ = add(&burst, c, "😮", at: 0.05)
        XCTAssertEqual(burst.liveBubbles(at: 0.06).map(\.emoji), ["🔥", "👏", "❤️", "😮"],
                       "😂 (count 1, oldest) went; 🔥 (count 2) stayed")
    }

    func testBacklogNeverFloats() {
        var burst = ReactionBurst()
        XCTAssertFalse(add(&burst, a, "🔥", at: 10.001, sent: 0))
        XCTAssertTrue(add(&burst, a, "🔥", at: 10.001, sent: 5))
        XCTAssertTrue(add(&burst, b, "😂", at: 20, sent: 0, mine: true))
        XCTAssertEqual(burst.liveBubbles(at: 20).first { $0.emoji == "😂" }?.mine, true)
    }

    func testSendThrottle() {
        var gate = ReactionSendGate()
        XCTAssertEqual([0, 0.1, 0.299, 0.3, 0.5, 0.6].map { gate.allow(at: $0) },
                       [true, false, false, true, false, true])
    }

    func testQuickBar() {
        XCTAssertEqual(ReactionBurst.quickBar(preferred: "❤️"), ["❤️", "🔥", "😂", "👏", "😮", "🎉"])
        XCTAssertEqual(ReactionBurst.quickBar(preferred: "🚀"), ["🚀", "🔥", "😂", "👏", "❤️", "😮"])
        XCTAssertEqual(ReactionBurst.quickBar(preferred: "+"), ["❤️", "🔥", "😂", "👏", "😮", "🎉"],
                       "a default that isn't one emoji falls back to ❤️")
    }

    func testRoomPayloadIsNip29() {
        let bytes = ReactionWire.encodeRoom("🔥")!
        XCTAssertEqual(String(data: bytes, encoding: .utf8), "🔥", "plain UTF-8, no JSON (fiatjaf, nips#2583)")
        XCTAssertEqual(ReactionWire.decodeRoom(bytes, topic: "nostr.reaction"), .init(emoji: "🔥", custom: nil))
        for old in ["nv.reaction", "edufeed.call", "flotilla.chat", ""] {
            XCTAssertNil(ReactionWire.decodeRoom(bytes, topic: old), "only nostr.reaction is read: \(old)")
        }
        XCTAssertEqual(ReactionWire.roomTopic, "nostr.reaction")
        XCTAssertNil(ReactionWire.encodeRoom("hello"))
    }

    func testRoomEmojiRule() {
        for ok in ["🔥", "❤️", "1️⃣", "#️⃣", "👨‍👩‍👧", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "👍🏽", "🇺🇸", "1", "#"] {
            XCTAssertEqual(ReactionWire.roomEmoji(ok), ok, ok)
        }
        for bad in ["a", " ", "🔥🔥", "<", "", "🔥 ", "é", "\u{200D}x"] {
            XCTAssertNil(ReactionWire.roomEmoji(bad), bad)
        }
    }

    func testRoomPayloadRejects() {
        func d(_ text: String) -> ReactionWire.RoomReaction? { ReactionWire.decodeRoom(Data(text.utf8), topic: "nostr.reaction") }
        XCTAssertNil(d(#"{"t":"react","e":"🔥"}"#), "the old JSON shape is dropped")
        XCTAssertNil(d(":p:"), "a shortcode")
        XCTAssertNil(d("<img src=x>"), "not an emoji")
        XCTAssertNil(d("🔥 "), "nothing is trimmed")
        XCTAssertNil(d("\n🔥"), "nothing is trimmed")
        XCTAssertNil(d("hello"))
        XCTAssertNil(d(""), "empty")
        XCTAssertNil(ReactionWire.decodeRoom(Data([0xff, 0xfe]), topic: "nostr.reaction"), "not UTF-8")
        XCTAssertNil(d("https://x.org/" + String(repeating: "a", count: 4100)), "over 4096 bytes")
    }

    func testRoomCustomEmoji() {
        let parrot = CustomEmoji(shortcode: "party_parrot", url: "https://example.org/parrot.gif",
                                 setAddress: "30030:\(a):party")
        let bytes = ReactionWire.encodeRoom("ignored", custom: parrot)!
        XCTAssertEqual(String(data: bytes, encoding: .utf8), "https://example.org/parrot.gif", "only the URL goes out")
        let got = ReactionWire.decodeRoom(bytes, topic: "nostr.reaction")
        XCTAssertEqual(got?.custom?.url, "https://example.org/parrot.gif")
        XCTAssertEqual(got?.custom?.shortcode, "parrot", "read out as its file name")
        XCTAssertNil(got?.custom?.setAddress)
        XCTAssertEqual(got?.emoji, ":parrot:")

        func d(_ text: String) -> ReactionWire.RoomReaction? { ReactionWire.decodeRoom(Data(text.utf8), topic: "nostr.reaction") }
        XCTAssertEqual(d("https://x.org/")?.custom?.shortcode, "emoji", "no file name")
        XCTAssertEqual(d("https://x.org/p%20q.png?s=1")?.custom?.shortcode, "pq")
        XCTAssertNil(d("http://x.org/p.png"), "https only")
        XCTAssertNil(d("HTTPS://x.org/p.png"), "starts with https://, exactly")
        XCTAssertNil(d("javascript:alert(1)"))
        XCTAssertNil(d("https://"), "no host")
        XCTAssertNil(d("https://x.org/p q.png"), "no spaces")
        XCTAssertNil(d("https://x.org/p.png "), "nothing is trimmed")
        XCTAssertNil(d("https://x.org/" + String(repeating: "a", count: 1020)), "url over 1024")
        XCTAssertNotNil(d("https://x.org/" + String(repeating: "a", count: 1000)), "url under 1024")
        XCTAssertNil(ReactionWire.encodeRoom("x", custom: CustomEmoji(shortcode: "p", url: "http://x.org/p")))
    }

    func testStreamTagsAndFilter() {
        let address = "30311:\(b):show"
        XCTAssertEqual(ReactionWire.streamTags(address: address, relay: "wss://r.example", host: b),
                       [["a", address, "wss://r.example"], ["p", b], ["k", "30311"]])
        let f = ReactionWire.streamFilter(address: address, since: 940)
        XCTAssertEqual(f["kinds"] as? [Int], [7])
        XCTAssertEqual(f["#a"] as? [String], [address])
        XCTAssertEqual(f["since"] as? Int64, 940)
        XCTAssertEqual(f["limit"] as? Int, 50)
    }

    func testStreamRowAcceptRules() {
        let address = "30311:\(b):show", now: Int64 = 10_000
        let e1 = String(repeating: "1", count: 64)
        func row(_ content: String = "🔥", at: Int64 = 9_995, kind: Int = 7, addr: String? = nil, pk: String? = nil,
                 me: String? = nil, hidden: Set<String> = [], valid: Bool = true,
                 verified: UnsafeMutablePointer<Int>? = nil) -> ReactionBurst.Reaction? {
            let pk = pk ?? a
            return ReactionWire.streamRow(id: e1, pubkey: pk, kind: kind, createdAt: at, content: content,
                                   tags: [["a", addr ?? address, "wss://r"], ["k", "30311"]], address: address,
                                   now: now, me: me, hidden: { hidden.contains($0) },
                                   verify: { verified?.pointee += 1; return valid })
        }
        XCTAssertEqual(row(), ReactionBurst.Reaction(id: e1, from: a, emoji: "🔥", at: 9_995, mine: false))
        XCTAssertEqual(row(me: a)?.mine, true)
        XCTAssertNil(row(valid: false), "not signed by who it says")
        XCTAssertNil(row(addr: "30311:\(b):other"), "another stream")
        XCTAssertNil(row("great"), "not an emoji")
        XCTAssertNil(row(at: now - 61, me: a), "too old, even yours")
        XCTAssertNil(row(at: now + 61), "from the future")
        XCTAssertNil(row(hidden: [a]), "blocked or muted")
        XCTAssertNil(row(kind: 1311), "a chat line")
        // Only lower-case hex keys: a second spelling would get past a block
        // (the verifier takes capitals) and the per-sender cap.
        XCTAssertNil(row(pk: a.uppercased(), hidden: [a]), "blocked, spelled in capitals")
        XCTAssertNil(row(pk: a.uppercased()), "any upper-case key")
        XCTAssertNil(row(pk: "npub1xyz"), "not a hex key")
        var checks = 0
        XCTAssertNil(row(at: now - 11, verified: &checks), "older than 10 s")
        XCTAssertEqual(checks, 0, "dropped before the signature check")
        XCTAssertEqual(row(at: now - 11, me: a)?.mine, true, "your own still comes back")
    }

    func testAFreshKeyFloodStaysBounded() {
        var burst = ReactionBurst()
        var shown = 0
        for i in 0..<5000 {
            let now = TimeInterval(i) * 0.01 // 100 a second
            if burst.add(.init(id: "f\(i)", from: "k\(i)", emoji: "🔥", at: now, mine: false), now: now) { shown += 1 }
            if i % 3 == 0 {
                burst.add(.init(id: "old\(i)", from: "o\(i)", emoji: "🔥", at: now - 20, mine: false), now: now)
            }
        }
        XCTAssertLessThanOrEqual(burst.memory.seen, ReactionBurst.memoryMax + 1)
        XCTAssertLessThanOrEqual(burst.memory.senders, ReactionBurst.memoryMax + 1)
        XCTAssertLessThanOrEqual(shown, 50 * ReactionBurst.burstMax + ReactionBurst.burstMax)
        XCTAssertTrue(burst.add(.init(id: "me1", from: "me", emoji: "🔥", at: 49.99, mine: true), now: 49.99),
                      "your own tap is never capped")
    }
}
