import XCTest
import Combine
@testable import MediaLogic

/// Profile load fix 2: a profile's relays ride the shared lookup sockets.
@MainActor
final class ProfileRelayLinkTests: XCTestCase {
    private final class FakeSocket: LookupConnection {
        let frameSubject = PassthroughSubject<String, Never>()
        let stateSubject = PassthroughSubject<LookupSocketState, Never>()
        var frames: AnyPublisher<String, Never> { frameSubject.eraseToAnyPublisher() }
        var states: AnyPublisher<LookupSocketState, Never> { stateSubject.eraseToAnyPublisher() }
        var sent: [String] = []
        var lastFailureTimedOut = false
        func open(_ url: URL) { stateSubject.send(.connecting) }
        func send(_ text: String) { sent.append(text) }
        func close() {}
        var reqIds: [String] { sent.compactMap { LookupSocketPool.route($0) }.filter { $0.type == "REQ" }.map(\.subId) }
        var closeIds: [String] { sent.compactMap { LookupSocketPool.route($0) }.filter { $0.type == "CLOSE" }.map(\.subId) }
    }

    private var sockets: [FakeSocket] = []
    private let relay = URL(string: "wss://relay.example.com")!
    private let parseQueue = DispatchQueue(label: "test.parse")

    private func makePool() -> LookupSocketPool {
        LookupSocketPool(makeConnection: { [unowned self] in let s = FakeSocket(); self.sockets.append(s); return s },
                         schedule: { _, _ in }, currentAccount: { "" })
    }

    private func event(_ id: String) -> String {
        """
        ["EVENT","%@",{"id":"\(id)","pubkey":"\(String(repeating: "a", count: 64))","created_at":1,"kind":1,"tags":[],"content":"x","sig":"\(String(repeating: "0", count: 128))"}]
        """
    }

    private func settle() {
        let done = expectation(description: "parsed")
        parseQueue.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 2)
    }

    /// A second profile open to the same relay uses the socket already open:
    /// no new handshake.
    func testSecondOpenReusesTheSocket() {
        let pool = makePool()
        let a = ProfileRelayLink(url: relay, pool: pool, parseQueue: parseQueue, onMessage: { _ in }, onUnanswered: { _ in })
        a.request(subId: "profile-1", filters: [["kinds": [1]]], keepOpen: true)
        sockets[0].stateSubject.send(.connected)
        let b = ProfileRelayLink(url: relay, pool: pool, parseQueue: parseQueue, onMessage: { _ in }, onUnanswered: { _ in })
        b.request(subId: "profile-2", filters: [["kinds": [1]]], keepOpen: true)
        XCTAssertEqual(sockets.count, 1)
        XCTAssertEqual(sockets[0].reqIds, ["profile-1", "profile-2"])
    }

    /// Events then EOSE arrive in order, and the opening subscription stays
    /// open past EOSE (it carries new posts); leaving CLOSEs it.
    func testOpeningSubscriptionStaysOpenUntilTheLinkCloses() {
        let pool = makePool()
        var got: [String] = []
        let link = ProfileRelayLink(url: relay, pool: pool, parseQueue: parseQueue, onMessage: { message in
            switch message {
            case .event(let e, _): got.append(e.id)
            case .done(let subId, _): got.append("done:\(subId)")
            }
        }, onUnanswered: { _ in XCTFail("answered") })
        link.request(subId: "profile-1", filters: [["kinds": [1]]], keepOpen: true)
        sockets[0].stateSubject.send(.connected)
        sockets[0].frameSubject.send(String(format: event("e1"), "profile-1"))
        sockets[0].frameSubject.send(#"["EOSE","profile-1"]"#)
        sockets[0].frameSubject.send(String(format: event("e2"), "profile-1"))
        settle()
        XCTAssertEqual(got, ["e1", "done:profile-1", "e2"])
        XCTAssertEqual(sockets[0].closeIds, [])
        link.disconnect()
        XCTAssertEqual(sockets[0].closeIds, ["profile-1"])
    }

    /// A page ends at its EOSE.
    func testPageEndsAtEose() {
        let pool = makePool()
        let link = ProfileRelayLink(url: relay, pool: pool, parseQueue: parseQueue, onMessage: { _ in }, onUnanswered: { _ in })
        link.request(subId: "older-1", filters: [["kinds": [1]]], keepOpen: false)
        sockets[0].stateSubject.send(.connected)
        sockets[0].frameSubject.send(#"["EOSE","older-1"]"#)
        XCTAssertEqual(sockets[0].closeIds, ["older-1"])
    }

    /// A refused socket answers for the relay: the page stops waiting on it.
    /// While it cools down, the next open skips it at once, no new dial.
    func testFailedRelayIsUnansweredAndSkippedWhileCoolingDown() {
        let pool = makePool()
        var unanswered: [String] = []
        let link = ProfileRelayLink(url: relay, pool: pool, parseQueue: parseQueue, onMessage: { _ in },
                                    onUnanswered: { unanswered.append($0) })
        link.request(subId: "profile-1", filters: [["kinds": [1]]], keepOpen: true)
        sockets[0].stateSubject.send(.failed)
        settle()
        XCTAssertEqual(unanswered, ["profile-1"])
        link.request(subId: "profile-2", filters: [["kinds": [1]]], keepOpen: true)
        settle()
        XCTAssertEqual(unanswered, ["profile-1", "profile-2"])
        XCTAssertEqual(sockets.count, 1, "no second dial while cooling down")
    }

    func testOnlyRelaySilenceCountsAsUnanswered() {
        XCTAssertFalse(ProfileRelayLink.isUnanswered(.eose))
        XCTAssertFalse(ProfileRelayLink.isUnanswered(.closed))
        XCTAssertFalse(ProfileRelayLink.isUnanswered(.cancelled))
        XCTAssertTrue(ProfileRelayLink.isUnanswered(.timeout))
        XCTAssertTrue(ProfileRelayLink.isUnanswered(.failed))
        XCTAssertTrue(ProfileRelayLink.isUnanswered(.skipped))
    }

    /// The profile load opens no sockets of its own any more.
    func testLoaderOpensNoSocketsOfItsOwn() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp/Views/Profile").standardized
        let loading = try String(contentsOf: dir.appendingPathComponent("ProfileFeedLoader+Loading.swift"), encoding: .utf8)
        XCTAssertFalse(loading.contains("WebSocketClient()"), "the opening load dials no socket of its own")
        XCTAssertTrue(loading.contains("ProfileRelayLink("))
    }
}
