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

    func testABadAddressBreaksTheLinkAndABadNodeToo() {
        // One bad address is a broken link, not a link with fewer addresses (Tron's audit N1).
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=nope&fips_addr=1.2.3.4:0&fips_addr=a%22b:1&fips_addr=10.0.0.2:4000"))
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=10.0.0.2:4000&fips_addr=&fips_port=4846"))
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

    // MARK: - Tron's Clave FIPS audit (2026-12-17)

    /// N1: fips_addr is dialed over UDP, so only private or mesh IPs.
    func testOnlyPrivateOrMeshAddressesAreDialed() {
        for ok in ["10.0.0.2:4000", "172.16.0.1:1", "172.31.255.255:65535", "192.168.1.5:47911",
                   "100.64.0.1:2121", "100.127.255.254:2121", "[fd00::1]:47911", "[fc12:3456::9]:80",
                   "[fd8f:1d2c:aa00::7]:2121"] {
            XCTAssertTrue(BunkerURI.isMeshHostPort(ok), ok)
            XCTAssertNotNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=\(ok)"), ok)
        }
        for bad in ["1.2.3.4:2121", "8.8.8.8:53", "172.32.0.1:1", "172.15.0.1:1", "100.128.0.1:1", "100.63.0.1:1",
                    "127.0.0.1:2121", "169.254.1.1:2121", "0.0.0.0:1", "255.255.255.255:1",
                    "[::1]:2121", "[fe80::1]:2121", "[fd00::1%en0]:80", "[dead]:80", "[]:80", "[2001:db8::1]:2121", "[::ffff:10.0.0.1]:2121",
                    "relay.example.com:2121", "localhost:2121", "box.fips:2121", "10.0.0.2", "10.0.0.2:0",
                    "10.0.0.2:65536", "10.0.0.2:+80", "fd00::1:2121", "[10.0.0.2]:1", "10.0.0.2.:1", "010.0.0.2:1"] {
            XCTAssertFalse(BunkerURI.isMeshHostPort(bad), bad)
            XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&fips_addr=\(bad)&fips_port=4846"), bad)
        }
    }

    func testAtMostFourAddresses() {
        let four = (1...4).map { "fips_addr=10.0.0.\($0):4000" }.joined(separator: "&")
        XCTAssertEqual(BunkerURI.parse("bunker://\(signer)?fips=\(node)&\(four)")?.fipsAddrs.count, 4)
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?fips=\(node)&\(four)&fips_addr=10.0.0.9:4000"))
    }

    /// N6: a link that names a FIPS part but does not parse is told apart
    /// from a relay link, so the app refuses it instead of dialing its relay=.
    func testNamesFipsSpotsBrokenFipsLinks() {
        for broken in ["bunker://\(signer)?relay=wss://r.example&fips=\(node)&fips_port=0",
                       "bunker://\(signer)?relay=wss://r.example&fips=npub1short&fips_port=4846",
                       "bunker://\(signer)?relay=wss://r.example&%66ips=\(node)",
                       "bunker://\(signer)?relay=wss://r.example&FIPS_ADDR=1.2.3.4:1"] {
            XCTAssertTrue(BunkerURI.namesFips(broken), broken)
        }
        XCTAssertNil(BunkerURI.parse("bunker://\(signer)?relay=wss://r.example&fips=\(node)&fips_port=0"))
        XCTAssertTrue(BunkerURI.namesFips("bunker://\(signer)?fips=\(node)&fips_port=4846"))
        XCTAssertFalse(BunkerURI.namesFips("bunker://\(signer)?relay=wss://r.example&secret=fips"))
        XCTAssertFalse(BunkerURI.namesFips("bunker://\(signer)?relay=wss://fips.example"))
    }
}

/// fips-signer-kit `vectors/links.json` (copied from fips-signer-kit main
/// 7a86e3c): the same answers as the kit's own parsers on every platform.
final class BunkerURIKitVectorTests: XCTestCase {
    static let v: [String: Any] = {
        let url = Bundle.module.url(forResource: "links", withExtension: "json", subdirectory: "Fixtures/FipsSignerKit")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func testValidLinks() throws {
        for c in Self.v["valid"] as! [[String: Any]] {
            let uri = c["uri"] as! String, note = c["note"] as? String ?? uri
            let info = try XCTUnwrap(BunkerURI.parse(uri), note)
            XCTAssertTrue(info.isFips, note)
            XCTAssertEqual(info.signerPubkey, c["signer"] as? String, note)
            XCTAssertEqual(info.fipsNode, c["node"] as? String, note)
            XCTAssertEqual(Int(info.fipsPort), c["port"] as? Int, note)
            XCTAssertEqual(info.fipsAddrs, c["addrs"] as? [String], note)
            XCTAssertEqual(info.secret, c["secret"] as? String ?? "", note)
            XCTAssertEqual(info.relayURL, "", "\(note): a relay is never kept")
            XCTAssertTrue(BunkerURI.namesFips(uri), note)
        }
    }

    func testBrokenLinksAreRefusedWhole() {
        for c in Self.v["broken"] as! [[String: Any]] {
            let uri = c["uri"] as! String, why = c["why"] as! String
            XCTAssertNil(BunkerURI.parse(uri), why)
            XCTAssertNil(BunkerURI.normalized(uri), why)
            // Names FIPS, so it's refused rather than sent on to Go with its relay=.
            if uri.lowercased().contains("fips") || uri.contains("%66ips") {
                XCTAssertTrue(BunkerURI.namesFips(uri) || BunkerURI.parse(uri) == nil, why)
            }
        }
    }

    func testNotFipsLinksAreNotFips() {
        for uri in Self.v["not_fips"] as! [String] {
            XCTAssertNotEqual(BunkerURI.parse(uri)?.isFips, true, uri)
            XCTAssertFalse(BunkerURI.namesFips(uri), uri)
        }
    }

    /// Spec §1.1: the two mismatches NV had.
    func testDuplicateAndCaseFixes() {
        let s = String(repeating: "ab", count: 32), n = "npub1flm7qjj49h2uj72adtza5s5dytmu49c4mkfu4z4p9tewfcwhuy7s60nkut"
        XCTAssertNil(BunkerURI.parse("bunker://\(s)?fips=\(n)&fips_port=4846&FIPS_PORT=80"), "two ports, any case")
        XCTAssertNil(BunkerURI.parse("bunker://\(s)?fips=\(n)&Fips=\(n)&fips_port=4846"), "two nodes, any case")
        let out = BunkerURI.withMeshRelay("bunker://\(s)?FIPS=\(n)&Fips_Port=4846&secret=x", meshRelay: "ws://127.0.0.1:1/t")
        XCTAssertEqual(out.flatMap(BunkerURI.parse)?.relayURL, "ws://127.0.0.1:1/t")
        XCTAssertFalse(out?.lowercased().contains("fips") ?? true, out ?? "")
    }
}
