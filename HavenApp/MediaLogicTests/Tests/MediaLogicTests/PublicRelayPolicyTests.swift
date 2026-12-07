import XCTest
@testable import MediaLogic

/// Relays someone else names (a group, a tagged person's inbox, a note
/// author's inbox) must be public: never this device or the local network.
final class PublicRelayPolicyTests: XCTestCase {
    func testLoopbackHoweverItIsSpelled() {
        for host in ["localhost", "localhost.", "LOCALHOST", "app.localhost", "127.0.0.1", "127.0.0.2", "127.1.2.3",
                     "0.0.0.0", "::1", "[::1]", "::", "::ffff:127.0.0.1", "[::ffff:7f00:1]", "0:0:0:0:0:0:0:1"] {
            XCTAssertTrue(PublicRelayPolicy.isLoopback(host), host)
        }
        for host in ["relay.example.com", "8.8.8.8", "128.0.0.1", "2001:4860::8888", "localhost.example.com"] {
            XCTAssertFalse(PublicRelayPolicy.isLoopback(host), host)
        }
    }

    func testPrivateNetworks() {
        for host in ["192.168.1.1", "10.0.0.5", "172.16.3.4", "169.254.1.1", "100.64.0.1", "fd00::1", "fe80::1",
                     "::ffff:192.168.1.1", "router", "nas.local", "box.lan", "x.home.arpa", "printer.local."] {
            XCTAssertTrue(PublicRelayPolicy.isPrivateNetwork(host), host)
        }
        for host in ["relay.damus.example", "1.1.1.1", "172.32.0.1", "2606:4700::1111"] {
            XCTAssertFalse(PublicRelayPolicy.isPrivateNetwork(host), host)
        }
    }

    func testAllowsPublicWebSocketRelaysOnly() {
        XCTAssertTrue(PublicRelayPolicy.allows("wss://relay.primal.net"))
        XCTAssertTrue(PublicRelayPolicy.allows("ws://relay.example.com:8080/path"))
        for url in ["wss://localhost.", "ws://127.0.0.1:4869", "wss://[::ffff:127.0.0.1]", "wss://192.168.1.10",
                    "wss://nas.local", "https://relay.example.com", "wss://user:pw@relay.example.com",
                    "wss://npub1abc.fips", "not a url", ""] {
            XCTAssertFalse(PublicRelayPolicy.allows(url), url)
        }
    }
}
