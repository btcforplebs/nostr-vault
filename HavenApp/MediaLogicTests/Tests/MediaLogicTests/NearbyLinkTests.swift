import XCTest
@testable import MediaLogic

/// NearbyLink's pure parts: the advert rules and the loopback relay, with two
/// fake engines on loopback and an in-memory "radio" between them. The radio
/// itself (AWDL) only runs on real devices.
final class NearbyAdvertTests: XCTestCase {
    let a = "npub1" + String(repeating: "q", count: 58)
    let b = "npub1" + String(repeating: "p", count: 58)

    func testAdvertCarriesOnlyTheMeshNpubAndVersion() {
        XCTAssertEqual(NearbyAdvert.txt(meshNpub: a), ["npub": a, "v": "1"])
    }

    func testPeerNpubRefusesOwnMissingAndMalformed() {
        XCTAssertEqual(NearbyAdvert.peerNpub(txt: ["npub": b, "v": "1"], ownNpub: a), b)
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": a, "v": "1"], ownNpub: a), "own advert")
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["v": "1"], ownNpub: a))
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": "npub1short", "v": "1"], ownNpub: a))
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": "nsec1" + String(repeating: "q", count: 58)], ownNpub: a))
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": "npub1" + String(repeating: "b", count: 58)], ownNpub: a), "b is not bech32")
    }

    /// Myco and upstream FIPS LAN discovery share `_fips._udp` (TXT
    /// `scope=fips-overlay-v1`); on the Moto NV linked to Myco on the same
    /// phone before Android filtered them. Only `v=1` with no `scope` counts.
    func testMycoAndUpstreamAdvertsAreSkipped() {
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": b, "scope": "fips-overlay-v1"], ownNpub: a))
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": b, "v": "1", "scope": "fips-overlay-v1"], ownNpub: a))
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": b], ownNpub: a), "no v")
        XCTAssertNil(NearbyAdvert.peerNpub(txt: ["npub": b, "v": "2"], ownNpub: a), "another version")
        XCTAssertEqual(NearbyAdvert.peerNpub(txt: ["npub": b, "v": "1"], ownNpub: a), b)
    }

    func testExactlyOneSideDials() {
        XCTAssertNotEqual(NearbyAdvert.shouldDial(own: a, peer: b), NearbyAdvert.shouldDial(own: b, peer: a))
    }

    func testOnlyAWDLCounts() {
        XCTAssertTrue(NearbyAdvert.isPeerToPeer(interfaceNames: ["awdl0"]))
        XCTAssertTrue(NearbyAdvert.isPeerToPeer(interfaceNames: ["en0", "awdl0"]))
        XCTAssertFalse(NearbyAdvert.isPeerToPeer(interfaceNames: ["lo0", "en0"]), "a FIPS node on this Mac or the home network")
        XCTAssertFalse(NearbyAdvert.isPeerToPeer(interfaceNames: []))
    }

    func testInboundAddressRule() {
        XCTAssertFalse(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: false, isLinkLocal: false, interfaceName: nil), "AWDL is never IPv4")
        XCTAssertFalse(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: false, isLinkLocal: false, interfaceName: "awdl0"))
        XCTAssertTrue(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: true, isLinkLocal: true, interfaceName: "awdl0"))
        XCTAssertFalse(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: true, isLinkLocal: true, interfaceName: "en0"))
        XCTAssertTrue(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: true, isLinkLocal: true, interfaceName: nil), "rechecked on ready")
        XCTAssertFalse(NearbyAdvert.inboundAddressMayBeAWDL(isIPv6: true, isLinkLocal: false, interfaceName: nil))
    }

    func testReadyPathMustBeAWDLOnly() {
        XCTAssertTrue(NearbyAdvert.pathIsAWDLOnly(interfaceNames: ["awdl0"]))
        XCTAssertFalse(NearbyAdvert.pathIsAWDLOnly(interfaceNames: ["en0", "awdl0"]), "any-of is not enough")
        XCTAssertFalse(NearbyAdvert.pathIsAWDLOnly(interfaceNames: []))
    }

    func testInboundAndOutboundHaveTheirOwnCaps() {
        XCTAssertGreaterThan(NearbyAdvert.maxInbound, 0)
        XCTAssertGreaterThan(NearbyAdvert.maxOutbound, 0)
        XCTAssertLessThan(NearbyAdvert.maxInboundPerHost, NearbyAdvert.maxInbound)
        XCTAssertLessThan(NearbyAdvert.unansweredTimeout, NearbyAdvert.idleTimeout)
    }

    func testServiceNameIsRandomAndNamesNoDevice() {
        let n = NearbyAdvert.randomServiceName()
        XCTAssertTrue(n.range(of: "^nv-[0-9a-f]{8}$", options: .regularExpression) != nil, n)
        XCTAssertNotEqual(n, NearbyAdvert.randomServiceName())
    }
}

/// Two pipes wired back to back: what one sends, the other receives.
final class FakePipe: NearbyPipe {
    var onReceive: ((Data) -> Void)?
    weak var other: FakePipe?
    private(set) var closed = false
    func send(_ datagram: Data) { if !closed { other?.onReceive?(datagram) } }
    func close() { closed = true }

    static func pair() -> (FakePipe, FakePipe) {
        let x = FakePipe(), y = FakePipe()
        x.other = y; y.other = x
        return (x, y)
    }
}

/// A UDP socket on 127.0.0.1 standing in for one engine.
final class FakeEngine {
    let fd: Int32
    let port: UInt16

    init() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var addr = NearbyRelay.loopback(port: 0)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var got = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        self.fd = fd
        port = UInt16(bigEndian: got.sin_port)
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close(fd) }

    func send(_ s: String, to port: UInt16) {
        var to = NearbyRelay.loopback(port: port)
        let d = Array(s.utf8)
        _ = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, d, d.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }

    /// The next datagram and the port it came from, or nil after 2 s.
    func receive() -> (String, UInt16)? {
        var buf = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
        guard n > 0 else { return nil }
        return (String(decoding: buf[0..<n], as: UTF8.self), UInt16(bigEndian: from.sin_port))
    }
}

final class NearbyRelayTests: XCTestCase {
    func testDatagramsCrossBothWaysAndAnswerToTheRelayPort() throws {
        let (engineA, engineB) = (FakeEngine(), FakeEngine())
        let (pipeA, pipeB) = FakePipe.pair()
        let relayA = try XCTUnwrap(NearbyRelay(pipe: pipeA, enginePort: engineA.port))
        let relayB = try XCTUnwrap(NearbyRelay(pipe: pipeB, enginePort: engineB.port))

        // A's engine was told B lives at relayA.port (NvFipsConnect).
        engineA.send("hello from A", to: relayA.port)
        let atB = try XCTUnwrap(engineB.receive(), "B's engine got nothing")
        XCTAssertEqual(atB.0, "hello from A")
        XCTAssertEqual(atB.1, relayB.port, "B's engine sees the peer at B's relay port")

        engineB.send("hello from B", to: atB.1)
        let atA = try XCTUnwrap(engineA.receive(), "A's engine got nothing back")
        XCTAssertEqual(atA.0, "hello from B")
        XCTAssertEqual(atA.1, relayA.port)
        XCTAssertLessThan(relayA.idle(), 2)
    }

    func testOnlyTheEnginesPortIsRelayed() throws {
        let (engineA, engineB, stranger) = (FakeEngine(), FakeEngine(), FakeEngine())
        let (pipeA, pipeB) = FakePipe.pair()
        let relayA = try XCTUnwrap(NearbyRelay(pipe: pipeA, enginePort: engineA.port))
        let relayB = try XCTUnwrap(NearbyRelay(pipe: pipeB, enginePort: engineB.port))
        defer { withExtendedLifetime(relayB) {} }
        stranger.send("not the engine", to: relayA.port)
        XCTAssertNil(engineB.receive(), "another local program's datagram went out on the radio")
    }

    /// Finding #1: junk from the radio must not keep a flow alive, and a flow
    /// the engine never answers reads as unanswered.
    func testOnlyEngineTrafficCountsAsActivity() throws {
        let engine = FakeEngine()
        let (pipe, far) = FakePipe.pair()
        let relay = try XCTUnwrap(NearbyRelay(pipe: pipe, enginePort: engine.port))
        defer { withExtendedLifetime(far) {} }
        usleep(300_000)
        far.send(Data("junk".utf8))
        XCTAssertNotNil(engine.receive(), "radio datagram reached the engine")
        XCTAssertFalse(relay.answered)
        XCTAssertGreaterThanOrEqual(relay.idle(), 0.3, "radio junk reset the idle clock")

        engine.send("reply", to: relay.port)
        let deadline = Date().addingTimeInterval(2)
        while !relay.answered && Date() < deadline { usleep(10_000) }
        XCTAssertTrue(relay.answered)
        XCTAssertLessThan(relay.idle(), 2)
    }

    func testCloseStopsRelayingAndClosesTheRadio() throws {
        let (engineA, engineB) = (FakeEngine(), FakeEngine())
        let (pipeA, pipeB) = FakePipe.pair()
        let relayA = try XCTUnwrap(NearbyRelay(pipe: pipeA, enginePort: engineA.port))
        let relayB = try XCTUnwrap(NearbyRelay(pipe: pipeB, enginePort: engineB.port))
        defer { withExtendedLifetime(relayB) {} }
        relayA.close()
        XCTAssertTrue(pipeA.closed)
        engineA.send("after close", to: relayA.port)
        XCTAssertNil(engineB.receive())
    }
}
