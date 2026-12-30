import Combine
import XCTest
@testable import MediaLogic

/// Feeds that stay open: a dropped line comes back, and scrolling ends only at the end.
final class LiveFeedLinesTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private var bag = Set<AnyCancellable>()

    private func waitFor(_ what: String, timeout: TimeInterval = 15, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(cond(), "timed out waiting for \(what)")
    }

    func testADroppedLineIsDialledAgainAndAsksAgain() throws {
        let server = try SlowCloseServer(closeReplyDelay: 0)
        defer { server.stop() }
        let client = WebSocketClient()
        var asked = 0, wanted = true
        client.keepOpen(server.url, wanted: { wanted }, ask: { _ in asked += 1 }).store(in: &bag)
        waitFor("the first ask") { asked == 1 }
        server.closeAll()
        waitFor("the ask after the drop") { asked == 2 }
        // Left the feed: the next drop stays down.
        wanted = false
        server.closeAll()
        waitFor("the drop") { client.connectionState != .connected }
        RunLoop.main.run(until: Date().addingTimeInterval(4.5))
        XCTAssertEqual(asked, 2)
        client.disconnect()
        bag.removeAll()
    }

    func testRedialsWaitLongerEachTime() {
        var redial = SocketRedial()
        XCTAssertEqual(redial.next(.disconnected, now: 0), .none, "not dialled yet")
        var waits: [TimeInterval] = []
        for _ in 0..<7 {
            XCTAssertEqual(redial.next(.connecting, now: 0), .none)
            if case .redial(let after) = redial.next(.error, now: 1) { waits.append(after) }
            XCTAssertEqual(redial.next(.disconnected, now: 1), .none, "the same drop, told twice")
        }
        XCTAssertEqual(waits, [2, 4, 8, 16, 32, 60, 60])
        _ = redial.next(.connecting, now: 100)
        XCTAssertEqual(redial.next(.connected, now: 100), .ask)
        XCTAssertEqual(redial.next(.connected, now: 101), .none, "asked once per line")
        XCTAssertEqual(redial.next(.disconnected, now: 200), .redial(after: 2), "a line that held starts over")
    }

    func testOneSilentRelayDoesNotEndScrolling() {
        var end = FeedPageEnd()
        end.pageDone(added: 0, answered: 0, asked: 3)
        XCTAssertFalse(end.reached, "offline is not the end")
        end.pageDone(added: 0, answered: 2, asked: 3)
        XCTAssertFalse(end.reached, "one relay was silent")
        end.pageDone(added: 4, answered: 1, asked: 3)
        end.pageDone(added: 0, answered: 2, asked: 3)
        end.pageDone(added: 0, answered: 2, asked: 3)
        XCTAssertFalse(end.reached)
        end.pageDone(added: 0, answered: 2, asked: 3)
        XCTAssertTrue(end.reached, "a relay that is always down doesn't keep it going for ever")
        var all = FeedPageEnd()
        all.pageDone(added: 0, answered: 3, asked: 3)
        XCTAssertTrue(all.reached)
    }

    func testAFeedTheWebNearlyEmptiesLooksFurtherBack() {
        XCTAssertTrue(FeedPageEnd.needsMore(shown: 0, received: 50, screened: true, limit: 1500))
        XCTAssertFalse(FeedPageEnd.needsMore(shown: 0, received: 50, screened: false, limit: 1500))
        XCTAssertFalse(FeedPageEnd.needsMore(shown: 10, received: 50, screened: true, limit: 1500))
        XCTAssertFalse(FeedPageEnd.needsMore(shown: 0, received: 1500, screened: true, limit: 1500))
        XCTAssertFalse(FeedPageEnd.needsMore(shown: 0, received: 0, screened: true, limit: 1500))
    }

    func testTheFeedsUseTheseRules() throws {
        for path in ["Views/Search/HashtagFeedModel.swift", "Views/RelaysFeed/RelaysFeedModel.swift", "Services/LiveChatService.swift"] {
            XCTAssertTrue(try source(path).contains("client.keepOpen("), path)
        }
        for path in ["Views/HashtagsFeedViews.swift", "Views/RelaysFeed/RelaysFeedView.swift",
                     "Views/GroupsFeed/GroupsFeedView.swift"] {
            let view = try source(path)
            XCTAssertTrue(view.contains(".onReceive(feedService.ownFeedRefresh)"), path)
            XCTAssertTrue(view.contains("model.pruneBlocked()"), path)
        }
        XCTAssertTrue(try source("Services/Feed/FeedService+Lifecycle.swift")
            .contains("if feedMode == .hashtags || feedMode == .relays || feedMode == .groups { ownFeedRefresh.send() }"))
        XCTAssertTrue(try source("Services/LiveChatService.swift").contains("FeedEventTime.isSane(createdAt)"))
    }
}
