import Network
import XCTest
@testable import MediaLogic

/// Tron's A1 (release check 2026-12-09): a link preview must refuse a page
/// when the address URLSession actually connected to is private, whatever
/// the earlier name check said.
final class PeerCheckingDelegateTests: XCTestCase {
    private func peer(_ a: String?, proxy: Bool = false) -> PrivateHostGuard.Peer {
        .init(address: a, viaProxy: proxy)
    }

    func testPublicPeersPass() {
        XCTAssertTrue(PrivateHostGuard.allPublic([peer("93.184.216.34")]))
        XCTAssertTrue(PrivateHostGuard.allPublic([peer("2606:4700::1111"), peer("8.8.8.8")]))
        XCTAssertTrue(PrivateHostGuard.allPublic([peer("10.0.0.1", proxy: true)]), "proxy dialled the name")
    }

    func testPrivateMissingOrNoPeersAreRefused() {
        for a in ["127.0.0.1", "192.168.1.1", "::1", "::ffff:10.0.0.1", "fe80::1%en0", "[::1]", "not-an-ip"] {
            XCTAssertFalse(PrivateHostGuard.allPublic([peer(a)]), a)
        }
        XCTAssertFalse(PrivateHostGuard.allPublic([peer(nil)]))
        XCTAssertFalse(PrivateHostGuard.allPublic([]))
        // A public first hop that redirects onto the LAN.
        XCTAssertFalse(PrivateHostGuard.allPublic([peer("93.184.216.34"), peer("192.168.0.1")]))
    }

    func testNoMetricsMeansRefused() {
        XCTAssertFalse(PeerCheckingDelegate().peersWerePublic)
    }

    /// A real request: "localhost" stands in for a name that rebinds to
    /// loopback after the check. The response arrives, and the delegate
    /// still reports the peer as private.
    func testRealConnectionToLoopbackIsFlagged() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = "<title>lan</title>"
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port?.rawValue)

        let session = URLSession(configuration: .ephemeral)
        let check = PeerCheckingDelegate()
        let (data, response) = try await session.data(from: URL(string: "http://localhost:\(port)/")!, delegate: check)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertFalse(data.isEmpty)
        // Metrics arrive before data(for:) returns, so the service's check
        // sees the real peer rather than failing closed for want of one.
        let peers = try XCTUnwrap(check.collectedPeers, "metrics not delivered before return")
        XCTAssertTrue(peers.contains { ["127.0.0.1", "::1"].contains($0.address ?? "") }, "\(peers)")
        XCTAssertFalse(check.peersWerePublic, "connected to loopback, so the page must be dropped")
    }
}
