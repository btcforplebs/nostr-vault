import XCTest
@testable import MediaLogic

/// FIPS links from a FIPS-only signer (Clave FIPS): no relay, a node npub, and
/// either a mesh port (`fips_port`, found by npub) or UDP addresses
/// (`fips_addr`, older links, mesh port 80).
final class BunkerURIFipsTests: XCTestCase {
    let signer = String(repeating: "ab", count: 32)
    let node = "npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"

    func testParsesAFipsLinkWithNoRelay() {
        let info = BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=192.168.1.5:47911&fips_addr=[fd00::1]:47911&secret=s1")
        XCTAssertEqual(info?.isFips, true)
        XCTAssertEqual(info?.relayURL, "")
        XCTAssertEqual(info?.fipsNode, node)
        XCTAssertEqual(info?.fipsAddrs, ["192.168.1.5:47911", "[fd00::1]:47911"])
        XCTAssertEqual(info?.secret, "s1")
        // An older link names no port: the signer is on mesh port 80.
        XCTAssertEqual(info?.fipsPort, 80)
        XCTAssertNotNil(BunkerURI.normalized("nostr:bunker:\(signer)?fips=\(node)&fips_addr=10.0.0.2:4000"))
    }

    func testDropsBadAddressesAndRefusesABadNode() {
        let info = BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=nope&fips_addr=1.2.3.4:0&fips_addr=a%22b:1&fips_addr=10.0.0.2:4000")
        XCTAssertEqual(info?.fipsAddrs, ["10.0.0.2:4000"])
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=npub1short&fips_addr=10.0.0.2:4000"))
        // No usable address: never looked up through Nostr, so not a link at all.
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)"))
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=nope&secret=x"))
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=nsec1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"))
    }

    func testRelayLinksAreUnchanged() {
        let info = BunkerURI.parse("bunker://\(signer)?relay=wss://relay.example.com&secret=x")
        XCTAssertEqual(info?.isFips, false)
        XCTAssertEqual(info?.relayURL, "wss://relay.example.com")
    }

    func testMeshRelayReplacesTheFipsPartsOnly() throws {
        let link = "bunker://\(signer)?fips=\(node)&fips_addr=10.0.0.2:4000&secret=s1"
        let out = try XCTUnwrap(BunkerURI.withMeshRelay(link, meshRelay: "ws://127.0.0.1:5555/tok"))
        let info = try XCTUnwrap(BunkerURI.parse(out))
        XCTAssertEqual(info.relayURL, "ws://127.0.0.1:5555/tok")
        XCTAssertEqual(info.secret, "s1")
        XCTAssertEqual(info.signerPubkey, signer)
        XCTAssertFalse(out.contains("fips"))
        XCTAssertTrue(out.hasSuffix("&mesh=1"), out)
    }

    /// mesh=1 buys the 120 s first connect in Go; a pasted mesh= is not kept.
    func testTheMeshMarkIsOursAndOnlyOnce() throws {
        let link = "bunker://\(signer)?fips=\(node)&fips_port=4846&mesh=0&secret=s1"
        let out = try XCTUnwrap(BunkerURI.withMeshRelay(link, meshRelay: "ws://127.0.0.1:5555/tok"))
        XCTAssertEqual(out.components(separatedBy: "mesh=").count, 2, out)
        XCTAssertTrue(out.hasSuffix("&mesh=1"), out)
    }

    // MARK: - fips_port (Clave FIPS on the FIPS Node app)

    func testParsesAPortOnlyLinkRoutedByNpub() throws {
        let info = try XCTUnwrap(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_port=4846&secret=s1"))
        XCTAssertTrue(info.isFips)
        XCTAssertEqual(info.relayURL, "")
        XCTAssertEqual(info.fipsNode, node)
        XCTAssertEqual(info.fipsAddrs, [], "no address: found by npub")
        XCTAssertEqual(info.fipsPort, 4846)
        XCTAssertEqual(info.secret, "s1")
        XCTAssertNotNil(BunkerURI.normalized("nostr:bunker:\(signer)?fips=\(node)&fips_port=4846"))
    }

    func testPortAndAddressesTogetherDialThatPort() {
        let info = BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=10.0.0.2:4000&fips_port=4846")
        XCTAssertEqual(info?.fipsAddrs, ["10.0.0.2:4000"])
        XCTAssertEqual(info?.fipsPort, 4846)
    }

    func testABadPortIsABrokenLinkNotPort80() {
        for bad in ["0", "65536", "-1", "+80", "80x", "", "%20"] {
            XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_port=\(bad)"), bad)
            XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=10.0.0.2:4000&fips_port=\(bad)"), bad)
        }
    }

    func testMeshRelayDropsThePortToo() throws {
        let link = "bunker://\(signer)?fips=\(node)&fips_port=4846&secret=s1"
        let out = try XCTUnwrap(BunkerURI.withMeshRelay(link, meshRelay: "ws://127.0.0.1:5555/tok"))
        XCTAssertFalse(out.contains("fips"), out)
        let info = try XCTUnwrap(BunkerURI.parse(out))
        XCTAssertEqual(info.relayURL, "ws://127.0.0.1:5555/tok")
        XCTAssertEqual(info.secret, "s1")
    }
}
