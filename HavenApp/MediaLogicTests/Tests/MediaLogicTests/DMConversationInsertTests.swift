import XCTest
@testable import MediaLogic

/// A received DM used to write the published conversations 3-5 times
/// (append, sort, unread, sortConversations). DMConversationInsert does it on
/// a local copy; the result must match append + sort exactly.
final class DMConversationInsertTests: XCTestCase {
    private func msg(_ id: String, _ t: Double) -> DMMessage {
        DMMessage(id: id, senderPubkey: "s", content: id, timestamp: Date(timeIntervalSince1970: t), isFromMe: false)
    }

    /// The old code path, kept here as the reference.
    private func oldAdd(_ m: DMMessage, unread: Bool, to id: String, in list: inout [DMConversation]) {
        if let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx].messages.append(m)
            list[idx].messages.sort(by: DMMessageOrder.isBefore)
            if unread { list[idx].unreadCount += 1 }
        } else {
            list.append(DMConversation(id: id, messages: [m], unreadCount: unread ? 1 : 0))
        }
        list.sort { ($0.lastMessage?.timestamp ?? .distantPast) > ($1.lastMessage?.timestamp ?? .distantPast) }
    }

    private func snapshot(_ list: [DMConversation]) -> [String] {
        list.map { "\($0.id):\($0.unreadCount):" + $0.messages.map(\.id).joined(separator: ",") }
    }

    func testMatchesTheOldAppendAndSortOnRandomBacklogs() {
        var rng = SystemRandomNumberGenerator()
        for run in 0..<200 {
            var old: [DMConversation] = []
            var new: [DMConversation] = []
            for i in 0..<120 {
                // Few distinct times so ties (the stable-order case) are common.
                let m = msg("r\(run)-\(i)", Double(Int.random(in: 0..<15, using: &rng)))
                let peer = "p\(Int.random(in: 0..<8, using: &rng))"
                let unread = Bool.random(using: &rng)
                oldAdd(m, unread: unread, to: peer, in: &old)
                DMConversationInsert.add(m, unread: unread, to: peer, in: &new)
                XCTAssertEqual(snapshot(new), snapshot(old), "run \(run) step \(i)")
            }
        }
    }

    func testNewConversationIsReportedAndPlacedByTime() {
        var list = [DMConversation(id: "a", messages: [msg("1", 30)], unreadCount: 0),
                    DMConversation(id: "b", messages: [msg("2", 10)], unreadCount: 0)]
        XCTAssertTrue(DMConversationInsert.add(msg("3", 20), unread: true, to: "c", in: &list))
        XCTAssertEqual(list.map(\.id), ["a", "c", "b"])
        XCTAssertEqual(list[1].unreadCount, 1)
        XCTAssertFalse(DMConversationInsert.add(msg("4", 40), unread: false, to: "b", in: &list))
        XCTAssertEqual(list.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(list[0].unreadCount, 0)
    }

    func testAnOlderMessageGoesInTimeOrderNotAtTheEnd() {
        var list = [DMConversation(id: "a", messages: [msg("1", 10), msg("2", 30)], unreadCount: 0)]
        DMConversationInsert.add(msg("3", 20), unread: false, to: "a", in: &list)
        XCTAssertEqual(list[0].messages.map(\.id), ["1", "3", "2"])
    }

    func testAnOutOfOrderListStillEndsSortedLikeSortConversations() {
        var old = [DMConversation(id: "a", messages: [msg("1", 10)], unreadCount: 0),
                   DMConversation(id: "b", messages: [msg("2", 30)], unreadCount: 0),
                   DMConversation(id: "c", messages: [msg("3", 20)], unreadCount: 0)]
        var new = old
        oldAdd(msg("4", 5), unread: false, to: "c", in: &old)
        DMConversationInsert.add(msg("4", 5), unread: false, to: "c", in: &new)
        XCTAssertEqual(snapshot(new), snapshot(old))
    }

    // MARK: - Messages of the same second

    private func same(_ id: String, rumor: String? = nil) -> DMMessage {
        var m = msg(id, 100)
        m.rumorId = rumor
        return m
    }

    func testABurstInOneSecondReadsTheSameHoweverItArrives() {
        let burst = ["c", "a", "e", "b", "d"].map { same("wrap-\($0)", rumor: $0) }
        for _ in 0..<30 {
            var list: [DMConversation] = []
            for m in burst.shuffled() { DMConversationInsert.add(m, unread: false, to: "p", in: &list) }
            XCTAssertEqual(list[0].messages.compactMap(\.rumorId), ["a", "b", "c", "d", "e"])
        }
    }

    func testAChatSavedByAnOlderBuildSettlesItsTiesOnly() {
        let saved = [msg("z", 5), same("2"), same("1"), msg("ahead", 300), msg("mine", 200)]
        let loaded = DMCacheFile.merge(loaded: [DMConversation(id: "p", messages: saved, unreadCount: 0)], live: [])
        XCTAssertEqual(loaded[0].messages.map(\.id), ["z", "1", "2", "ahead", "mine"])
    }
}
