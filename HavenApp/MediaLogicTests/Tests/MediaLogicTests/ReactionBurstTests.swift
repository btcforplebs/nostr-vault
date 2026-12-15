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
        XCTAssertEqual(ReactionWire.legacyTopic, "nv.reaction")
        XCTAssertEqual(ReactionWire.edufeedTopic, "edufeed.call")
        XCTAssertEqual(ReactionWire.legacyMaxBytes, 64)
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
        let bytes = ReactionWire.encodeRoom("🔥", nonce: "k3f9x2ab")!
        XCTAssertEqual(String(data: bytes, encoding: .utf8), "{\"e\":\"🔥\",\"n\":\"k3f9x2ab\",\"t\":\"react\"}")
        let got = ReactionWire.decodeRoom(bytes, topic: "nostr.reaction")
        XCTAssertEqual(got, .init(emoji: "🔥", nonce: "k3f9x2ab", custom: nil))
        XCTAssertEqual(ReactionWire.decodeRoom(bytes, topic: "edufeed.call"), got, "edufeed sends the same payload")
        XCTAssertNil(ReactionWire.decodeRoom(bytes, topic: "flotilla.chat"), "another topic")
        XCTAssertNil(ReactionWire.decodeRoom(bytes, topic: ""))
        XCTAssertNil(ReactionWire.encodeRoom("hello", nonce: "x"))
        XCTAssertNil(ReactionWire.encodeRoom("🔥", nonce: ""), "a nonce is 1 to 32 characters")
        XCTAssertNil(ReactionWire.encodeRoom("🔥", nonce: String(repeating: "n", count: 33)))
        XCTAssertNotEqual(ReactionWire.newNonce(), ReactionWire.newNonce())
    }

    func testRoomPayloadRejects() {
        func d(_ json: String, _ topic: String = "nostr.reaction") -> ReactionWire.RoomReaction? {
            ReactionWire.decodeRoom(Data(json.utf8), topic: topic)
        }
        XCTAssertNotNil(d(#"{"t":"react","e":"🔥","n":"a","extra":1}"#), "unknown fields are ignored")
        XCTAssertNil(d(#"{"t":"raise_hand","e":"🔥","n":"a"}"#), "another t")
        XCTAssertNil(d(#"{"e":"🔥","n":"a"}"#), "no t")
        XCTAssertNil(d(#"{"t":"react","e":"🔥"}"#), "no nonce")
        XCTAssertNil(d(#"{"t":"react","e":"<img src=x>","n":"a"}"#), "not an emoji")
        XCTAssertNil(d(#"{"t":"react","e":":p:","n":"a"}"#), "a shortcode without custom")
        XCTAssertNil(d("🔥"), "not JSON")
        XCTAssertNil(ReactionWire.decodeRoom(Data([0xff, 0xfe]), topic: "nostr.reaction"), "not UTF-8")
        let big = #"{"t":"react","e":"🔥","n":"a","pad":""# + String(repeating: "x", count: 2100) + #""}"#
        XCTAssertNil(d(big), "over 2048 bytes")
    }

    func testRoomCustomEmoji() {
        let parrot = CustomEmoji(shortcode: "party_parrot", url: "https://example.org/parrot.gif",
                                 setAddress: "30030:\(a):party")
        let bytes = ReactionWire.encodeRoom("ignored", custom: parrot, nonce: "k3")!
        let json = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        XCTAssertEqual(json["e"] as? String, ":party_parrot:")
        XCTAssertEqual((json["custom"] as? [String: String])?["set"], "30030:\(a):party")
        XCTAssertEqual(ReactionWire.decodeRoom(bytes, topic: "nostr.reaction"),
                       .init(emoji: ":party_parrot:", nonce: "k3", custom: parrot))

        func d(_ custom: String, e: String = ":p:") -> ReactionWire.RoomReaction? {
            ReactionWire.decodeRoom(Data(#"{"t":"react","e":"\#(e)","n":"a","custom":\#(custom)}"#.utf8),
                                    topic: "nostr.reaction")
        }
        XCTAssertEqual(d(#"{"shortcode":"p","url":"https://x.org/p.png"}"#)?.custom?.url, "https://x.org/p.png")
        XCTAssertNil(d(#"{"shortcode":"p","url":"http://x.org/p.png"}"#), "https only")
        XCTAssertNil(d(#"{"shortcode":"p","url":"javascript:alert(1)"}"#))
        XCTAssertNil(d(#"{"shortcode":"p q","url":"https://x.org/p.png"}"#, e: ":p q:"), "bad shortcode")
        XCTAssertNil(d(#"{"shortcode":"p","url":"https://x.org/p.png"}"#, e: ":other:"), "e must be :shortcode:")
        XCTAssertNil(d(#"{"shortcode":"p","url":"https://x.org/"# + String(repeating: "a", count: 1020) + #""}"#),
                     "url over 1024")
        XCTAssertNil(d(#""p""#), "custom not an object")
        XCTAssertNil(ReactionWire.encodeRoom("x", custom: CustomEmoji(shortcode: "p", url: "http://x.org/p"), nonce: "a"))
    }

    func testOldNvReactionStillReads() {
        let old = Data(#"{"e":"🔥"}"#.utf8)
        XCTAssertEqual(ReactionWire.decodeRoom(old, topic: "nv.reaction"), .init(emoji: "🔥", nonce: nil, custom: nil))
        XCTAssertNil(ReactionWire.decodeRoom(old, topic: "nostr.reaction"), "the new topic needs t and n")
        let big = try! JSONSerialization.data(withJSONObject: ["e": "🔥", "pad": String(repeating: "x", count: 60)])
        XCTAssertNil(ReactionWire.decodeRoom(big, topic: "nv.reaction"), "over 64 bytes")
        XCTAssertNil(ReactionWire.decodeRoom(Data(#"{"e":"<b>"}"#.utf8), topic: "nv.reaction"))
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
