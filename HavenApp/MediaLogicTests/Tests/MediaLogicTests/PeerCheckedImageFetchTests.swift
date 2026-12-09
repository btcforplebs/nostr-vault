import Network
import XCTest
@testable import MediaLogic

/// Tod's follow-up to A1: a link preview's og:image gets the same
/// connected-peer rule as the page.
final class PeerCheckedImageFetchTests: XCTestCase {
    private let url = URL(string: "https://example.com/og.png")!
    private func reply(_ code: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
    }

    func testAcceptKeepsOnlyPublicPeerOkReplies() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(PeerCheckedImageFetch.accept(png, reply(200), peersPublic: true), png)
        XCTAssertNil(PeerCheckedImageFetch.accept(png, reply(200), peersPublic: false), "private peer")
        XCTAssertNil(PeerCheckedImageFetch.accept(png, reply(404), peersPublic: true))
        XCTAssertNil(PeerCheckedImageFetch.accept(Data(), reply(200), peersPublic: true))
        let huge = Data(count: PeerCheckedImageFetch.maxBytes + 1)
        XCTAssertNil(PeerCheckedImageFetch.accept(huge, reply(200), peersPublic: true))
    }

    func testNameCheckRefusesPrivateHostsWithoutAsking() {
        for s in ["http://127.0.0.1/a.png", "http://localhost/a.png", "http://192.168.1.1/a.png", "file:///a.png"] {
            XCTAssertFalse(PeerCheckedImageFetch.nameAllowed(URL(string: s)!), s)
        }
    }

    /// A name that passed its check but connects to loopback (what a
    /// rebinding answer does): the server replies 200 with an image, and
    /// the fetch still returns nothing.
    func testImageFromLoopbackPeerIsDropped() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let served = ServedCount()
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { conn in
            served.bump()
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                var reply = Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(png.count)\r\nConnection: close\r\n\r\n".utf8)
                reply.append(png)
                conn.send(content: reply, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port?.rawValue)
        let target = URL(string: "http://localhost:\(port)/og.png")!
        let session = URLSession(configuration: .ephemeral)

        let got = await PeerCheckedImageFetch.data(from: target, session: session, nameCheck: { _ in true })
        XCTAssertNil(got)
        XCTAssertEqual(served.value, 1, "the request went out, so nil came from the peer check")

        // The default name check refuses it before any connection.
        let refused = await PeerCheckedImageFetch.data(from: target, session: session)
        XCTAssertNil(refused)
        XCTAssertEqual(served.value, 1)
    }
}

private final class ServedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
