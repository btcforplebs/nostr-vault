import XCTest
@testable import MediaLogic

/// P9-5 Apple twin (Android #3111): chat is read from the stream's relays and
/// the two fallbacks only; a line still goes everywhere it went before.
final class LiveChatReadCapTests: XCTestCase {
    private let stream = ["wss://s1.example", "wss://s2.example"]
    private let feed = ["wss://f1.example", "wss://f2.example", "wss://f3.example",
                        "wss://f4.example", "wss://f5.example"]

    func testTwoNamedRelaysReadFourNotFive() {
        XCTAssertEqual(LiveChat.chatReadRelays(streamRelays: stream),
                       stream + LiveChat.defaultChatRelays)
    }

    func testNoFeedRelayIsRead() {
        let reads = Set(LiveChat.chatReadRelays(streamRelays: []))
        XCTAssertEqual(reads, Set(LiveChat.defaultChatRelays))
        XCTAssertTrue(reads.isDisjoint(with: feed))
    }

    func testSendsReachTheSameRelaysOnceEach() {
        for named in [stream, [], ["wss://only.example"]] {
            let reads = LiveChat.chatReadRelays(streamRelays: named)
            let sendOnly = LiveChat.chatSendOnlyRelays(streamRelays: named, userRelays: feed)
            XCTAssertEqual(Set(reads + sendOnly), Set(LiveChat.chatRelays(streamRelays: named, userRelays: feed)))
            XCTAssertTrue(Set(reads).isDisjoint(with: sendOnly))
        }
    }
}
