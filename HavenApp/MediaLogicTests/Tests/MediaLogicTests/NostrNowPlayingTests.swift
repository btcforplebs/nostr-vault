import XCTest
@testable import MediaLogic

/// gruuv fit item 5: "Listening now" from follows' kind 30315 `d` music
/// statuses (live Amethyst sample, relay.primal.net 2026-12-06).
final class NostrNowPlayingTests: XCTestCase {
    private let now = 1_796_554_800

    private func status(_ pk: String, _ text: String, at: Int, expires: Int? = nil, d: String = "music",
                        id: String? = nil, extra: [[String]] = []) -> NostrNowPlaying? {
        var tags = [["d", d]] + extra
        if let expires { tags.append(["expiration", String(expires)]) }
        return NostrNowPlaying.parse(kind: 30315, eventId: id ?? "\(pk)\(at)", pubkey: pk, createdAt: at,
                                     tags: tags, content: text)
    }

    func testAmethystStatus() throws {
        let s = try XCTUnwrap(status("EB7B", "Negoro Angin (Remix) - Risky Fvnky V2", at: 1_796_554_787,
                                     expires: 1_796_555_332, extra: [["client", "Amethyst"], ["r", "https://e.com/s"]]))
        XCTAssertEqual(s.pubkey, "eb7b")
        XCTAssertEqual(s.text, "Negoro Angin (Remix) - Risky Fvnky V2")
        XCTAssertEqual(s.link?.host, "e.com")
        XCTAssertNil(status("a", "At work", at: now, d: "general"), "only music statuses")
        XCTAssertNil(NostrNowPlaying.parse(kind: 1, eventId: "x", pubkey: "a", createdAt: now, tags: [["d", "music"]], content: "x"))
    }

    func testOnlyWhatIsStillPlayingNewestPerPerson() {
        let list = [
            status("a", "Old song", at: now - 300, expires: now + 100),
            status("a", "New song", at: now - 60, expires: now + 200),
            status("b", "Expired", at: now - 600, expires: now - 1),
            status("c", "No expiry, recent", at: now - 3_600),
            status("d", "No expiry, stale", at: now - 3 * 3_600),
            status("e", "Playing", at: now - 500, expires: now + 50),
            status("e", "", at: now - 10),   // cleared
        ].compactMap { $0 }
        XCTAssertEqual(NostrNowPlaying.current(list, now: now).map(\.text), ["New song", "No expiry, recent"])
    }
}
