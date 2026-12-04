import XCTest
@testable import MediaLogic

/// Catch Up / Popular replies under a card keep to your web whatever the
/// Global shield says (Logen 2026-12-04); only Global follows Everyone.
final class FeedThreadReplyGateTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let author = String(repeating: "b", count: 64)
    private let friend = String(repeating: "c", count: 64)
    private let stranger = String(repeating: "f", count: 64)

    private func gate(mutes: MuteList = .empty) -> WebGate.Web {
        WebGate.Web(own: [me], web: [friend], mutes: mutes)
    }

    private func admits(_ signer: String, content: String = "gm", reach: WebGate.Reach,
                        in web: WebGate.Web? = nil) -> Bool {
        FeedThreadReplyGate.admits(id: "r1", author: signer, content: content, tags: [["e", "root", "", "root"]],
                                   parentId: "root", in: web ?? gate(), reach: reach, always: [author, me])
    }

    func testStrangerReplyDroppedFromCatchUpWhileGlobalOnEveryone() {
        let reach = FeedThreadReplyGate.reach(isGlobal: false, globalShowsEveryone: true)
        XCTAssertEqual(reach, .web, "the Everyone shield is Global's alone")
        XCTAssertFalse(admits(stranger, reach: reach), "a stranger's reply stays out of Catch Up")
        XCTAssertTrue(admits(friend, reach: reach))
        XCTAssertTrue(admits(author, reach: reach), "the post's author always shows")
        XCTAssertTrue(admits(me, reach: reach))
    }

    func testGlobalOnEveryoneStillShowsEveryone() {
        let reach = FeedThreadReplyGate.reach(isGlobal: true, globalShowsEveryone: true)
        XCTAssertEqual(reach, .everyone)
        XCTAssertTrue(admits(stranger, reach: reach), "Global itself is unchanged")
    }

    func testGlobalOnWebKeepsToWeb() {
        let reach = FeedThreadReplyGate.reach(isGlobal: true, globalShowsEveryone: false)
        XCTAssertFalse(admits(stranger, reach: reach))
    }

    func testMutedWordHidesAFriendsReply() {
        let muted = gate(mutes: MuteList(publicTags: [["word", "airdrop"]]))
        XCTAssertFalse(admits(friend, content: "claim your airdrop", reach: .web, in: muted))
        XCTAssertFalse(admits(friend, content: "claim your airdrop", reach: .everyone, in: muted),
                       "mutes hold even on Global Everyone")
    }

    func testOneHopOutIsNotEnough() {
        let web = WebGate.Web(own: [me], web: [friend], loose: [stranger])
        XCTAssertFalse(admits(stranger, reach: .web, in: web))
    }
}
