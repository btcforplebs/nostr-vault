import Network
import XCTest
@testable import MediaLogic

/// A feed someone else picked is only asked for at a public address.
final class PodcastFeedLoaderFetchTests: XCTestCase {
    private static let rss = """
    <?xml version="1.0"?><rss version="2.0"><channel><title>Show</title>\
    <item><title>One</title><guid>1</guid><enclosure url="https://example.com/1.mp3" type="audio/mpeg" length="1"/></item>\
    </channel></rss>
    """

    private func ok() -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nContent-Length: \(Self.rss.utf8.count)\r\nConnection: close\r\n\r\n\(Self.rss)"
    }

    /// Serves `reply` to every request on loopback, counting the connections.
    private func serve(_ reply: String) async throws -> (listener: NWListener, url: String, count: Count) {
        let count = Count()
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { conn in
            count.bump()
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        return (listener, "http://localhost:\(try XCTUnwrap(listener.port?.rawValue))/feed.xml", count)
    }

    private func loaded(_ result: Result<PodcastFeed, PodcastFeedLoader.LoadError>) -> Bool {
        if case .success = result { return true }
        return false
    }

    func testNoRequestGoesToAPrivateAddress() async throws {
        let server = try await serve(ok())
        defer { server.listener.cancel() }
        let refused = await PodcastFeedLoader.fetch(server.url, publicOnly: true)
        XCTAssertFalse(loaded(refused))
        XCTAssertEqual(server.count.value, 0)

        // A feed you added yourself may be on your own network.
        let own = await PodcastFeedLoader.fetch(server.url)
        XCTAssertTrue(loaded(own))
        XCTAssertEqual(server.count.value, 1)
    }

    func testAReplyFromAPrivatePeerIsStillDropped() async throws {
        let server = try await serve(ok())
        defer { server.listener.cancel() }
        let result = await PodcastFeedLoader.fetch(server.url, publicOnly: true, nameCheck: { _ in true })
        XCTAssertFalse(loaded(result))
        XCTAssertEqual(server.count.value, 1)
    }

    func testARedirectToAPrivateAddressIsStillNotFollowed() async throws {
        let target = try await serve(ok())
        defer { target.listener.cancel() }
        let first = try await serve("HTTP/1.1 302 Found\r\nLocation: \(target.url)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { first.listener.cancel() }
        let result = await PodcastFeedLoader.fetch(first.url, publicOnly: true, nameCheck: { _ in true })
        XCTAssertFalse(loaded(result))
        XCTAssertEqual(first.count.value, 1)
        XCTAssertEqual(target.count.value, 0)
    }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
