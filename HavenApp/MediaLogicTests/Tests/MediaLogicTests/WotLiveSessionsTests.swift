import XCTest
@testable import MediaLogic

/// Who the WOT tab's live rings show for a stream. Android twin: `WotLiveSessionsTest.kt`.
final class WotLiveSessionsTests: XCTestCase {
    private let friend = String(repeating: "a", count: 64), service = String(repeating: "b", count: 64)

    /// `signer`'s stream with the friend as its live host (`LiveHost` decides that).
    private func live(signer: String, status: String = "live", blocked: Set<String> = []) -> [WotLiveSession] {
        let event = LiveStatusBook.Event(id: "e", pubkey: signer, createdAt: 1_000, tags: [
            ["d", "s"], ["status", status], ["title", "Show"], ["streaming", "https://zap.stream/s"], ["p", friend, "", "Host"]], host: friend)
        return WotLiveSessions.streams([event], wot: [friend], blocked: blocked, now: 1_010)
    }

    func testAServicesStreamShowsItsHost() {
        XCTAssertEqual(live(signer: service).map(\.members), [[friend]])
        XCTAssertEqual(live(signer: service, status: "ended"), [])
        XCTAssertEqual(live(signer: service, blocked: [friend]), [])
    }

    func testABlockedSignerCantMakeAFriendLookLive() {
        XCTAssertEqual(live(signer: service, blocked: [service]), [])
    }
}
