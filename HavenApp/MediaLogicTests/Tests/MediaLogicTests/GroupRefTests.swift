import XCTest
@testable import MediaLogic

/// Every way a NIP-29 group reaches the app goes through one parser, with
/// one set of refusals (groups rebuild A1).
final class GroupRefTests: XCTestCase {
    private func naddr(kind: UInt32, d: String, relays: [String], pubkey: String = String(repeating: "c", count: 64)) -> String {
        var tlv = Bech32.tlvEntry(type: 0, data: Data(d.utf8))!
        for r in relays { tlv += Bech32.tlvEntry(type: 1, data: Data(r.utf8))! }
        tlv += Bech32.tlvEntry(type: 2, data: Bech32.hexToData(pubkey)!)!
        tlv += Bech32.tlvEntry(type: 3, data: withUnsafeBytes(of: kind.bigEndian) { Data($0) })!
        return Bech32.encode(hrp: "naddr", data: tlv)!
    }

    func testHostQuoteIdAssumesWss() throws {
        let ref = try GroupRef.parse("  spatia-arcana.com'greytriathoughd \n").get()
        XCTAssertEqual(ref.relayURL, "wss://spatia-arcana.com")
        XCTAssertEqual(ref.groupId, "greytriathoughd")
        XCTAssertEqual(ref.canonicalId, "spatia-arcana.com'greytriathoughd")
    }

    func testNaddrOfKind39000UsesItsRelayHint() throws {
        let code = naddr(kind: 39000, d: "studygroup1", relays: ["wss://Groups.Example.com/", "wss://second.example.com"])
        XCTAssertEqual(try GroupRef.parse(code).get(), GroupRef(relayURL: "wss://groups.example.com", groupId: "studygroup1"))
        XCTAssertEqual(try GroupRef.parse("nostr:" + code).get().groupId, "studygroup1")
    }

    func testNaddrOfAnotherKindOrWithoutRelayIsRefused() {
        XCTAssertEqual(GroupRef.parse(naddr(kind: 30023, d: "x", relays: ["wss://a.com"])), .failure(.notAGroup))
        XCTAssertEqual(GroupRef.parse(naddr(kind: 39000, d: "x", relays: [])), .failure(.noRelay))
    }

    func testRelayAndIdTypedApart() throws {
        let ref = try GroupRef.make(relay: "wss://relay.example.com:4443/groups/", groupId: "_").get()
        XCTAssertEqual(ref.relayURL, "wss://relay.example.com:4443/groups")
        XCTAssertEqual(ref.host, "relay.example.com:4443")
    }

    func testMeshAndFipsRelaysAreRefused() {
        XCTAssertEqual(GroupRef.parse("abc.fips'g"), .failure(.meshRelay))
        XCTAssertEqual(GroupRef.make(relay: "wss://npub1xyz.FIPS.", groupId: "g"), .failure(.meshRelay))
        XCTAssertEqual(GroupRef.make(relay: "fipsmesh://abc/", groupId: "g"), .failure(.meshRelay))
        XCTAssertEqual(GroupRef.make(relay: "nvfips://abc", groupId: "g"), .failure(.meshRelay))
        XCTAssertEqual(GroupRef.parse(naddr(kind: 39000, d: "g", relays: ["wss://n.fips"])), .failure(.meshRelay))
    }

    func testUnencryptedRelayOnlyOnLoopbackAndOnlyWhenAllowed() {
        XCTAssertEqual(GroupRef.make(relay: "ws://relay.example.com", groupId: "g", allowLoopbackWS: true), .failure(.insecureRelay))
        XCTAssertEqual(GroupRef.make(relay: "ws://127.0.0.1:7447", groupId: "g"), .failure(.loopbackRelay))
        XCTAssertEqual(GroupRef.make(relay: "wss://localhost:3355", groupId: "g"), .failure(.loopbackRelay))
        XCTAssertEqual(GroupRef.make(relay: "wss://[::1]", groupId: "g"), .failure(.loopbackRelay))
        XCTAssertEqual(GroupRef.parse("127.0.0.1'g"), .failure(.loopbackRelay))
        XCTAssertEqual(try GroupRef.make(relay: "wss://[2606:4700:4700::1111]:443/", groupId: "g").get().relayURL, "wss://[2606:4700:4700::1111]:443")
        XCTAssertEqual(try GroupRef.make(relay: "ws://127.0.0.1:7447", groupId: "g", allowLoopbackWS: true).get().relayURL,
                       "ws://127.0.0.1:7447")
        XCTAssertEqual(GroupRef.make(relay: "https://relay.example.com", groupId: "g"), .failure(.badRelay))
    }

    func testBadRelaysAndIds() {
        XCTAssertEqual(GroupRef.make(relay: "wss://user:pw@relay.example.com", groupId: "g"), .failure(.badRelay))
        XCTAssertEqual(GroupRef.make(relay: "wss://relay.example.com?x=1", groupId: "g"), .failure(.badRelay))
        XCTAssertEqual(GroupRef.make(relay: "not a url", groupId: "g"), .failure(.badRelay))
        XCTAssertEqual(GroupRef.make(relay: "wss://relay.example.com", groupId: "bad id"), .failure(.badId))
        XCTAssertEqual(GroupRef.make(relay: "wss://relay.example.com", groupId: ""), .failure(.badId))
        XCTAssertEqual(GroupRef.make(relay: "wss://relay.example.com", groupId: String(repeating: "a", count: 129)), .failure(.badId))
        XCTAssertEqual(GroupRef.parse("no quote here"), .failure(.notAGroup))
        XCTAssertEqual(GroupRef.parse("host'a'b"), .failure(.notAGroup))
    }

    func testSameGroupFromDifferentSpellingsIsOneRef() throws {
        let a = try GroupRef.parse("Relay.Example.com'g").get()
        let b = try GroupRef.make(relay: "WSS://relay.example.com/", groupId: "g").get()
        XCTAssertEqual(a, b)
        XCTAssertEqual(Set([a, b]).count, 1)
    }
}
