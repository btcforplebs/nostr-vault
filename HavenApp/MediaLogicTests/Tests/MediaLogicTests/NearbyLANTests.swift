import Network
import XCTest
@testable import MediaLogic

/// Nearby over a hotspot/shared Wi-Fi (an Android phone's hotspot): which
/// interfaces and addresses count, matching the Rust NvFipsConnectLocal rule.
final class NearbyLANTests: XCTestCase {
    func testLANInterfaces() {
        XCTAssertTrue(NearbyLAN.isLAN(interfaceName: "en0"))
        XCTAssertTrue(NearbyLAN.isLAN(interfaceName: "bridge100"), "an iPhone or Mac sharing its connection")
        XCTAssertFalse(NearbyLAN.isLAN(interfaceName: "awdl0"))
        XCTAssertFalse(NearbyLAN.isLAN(interfaceName: "lo0"))
        XCTAssertFalse(NearbyLAN.isLAN(interfaceName: "pdp_ip0"), "cellular")
        XCTAssertFalse(NearbyLAN.isLAN(interfaceName: "utun3"), "a VPN")
        XCTAssertTrue(NearbyLAN.pathIsLANOnly(interfaceNames: ["en0"]))
        XCTAssertFalse(NearbyLAN.pathIsLANOnly(interfaceNames: ["en0", "pdp_ip0"]))
        XCTAssertFalse(NearbyLAN.pathIsLANOnly(interfaceNames: []))
    }

    func testOnlyPrivateAndLinkLocalIPv4() {
        for ok: [UInt8] in [[10, 0, 0, 2], [172, 16, 0, 1], [172, 31, 9, 9], [192, 168, 43, 1], [192, 168, 49, 1], [172, 20, 10, 2], [169, 254, 3, 4]] {
            XCTAssertTrue(NearbyLAN.isNearbyV4(ok), "\(ok)")
        }
        for bad: [UInt8] in [[8, 8, 8, 8], [172, 32, 0, 1], [172, 15, 0, 1], [192, 169, 0, 1], [127, 0, 0, 1], [100, 64, 0, 1], [1, 2, 3]] {
            XCTAssertFalse(NearbyLAN.isNearbyV4(bad), "\(bad)")
        }
    }

    func testInboundSender() {
        XCTAssertTrue(NearbyLAN.inboundMayBeLAN(v4: [192, 168, 43, 7], isLinkLocalV6: false, interfaceName: "en0"))
        XCTAssertTrue(NearbyLAN.inboundMayBeLAN(v4: [192, 168, 43, 7], isLinkLocalV6: false, interfaceName: nil))
        XCTAssertFalse(NearbyLAN.inboundMayBeLAN(v4: [8, 8, 8, 8], isLinkLocalV6: false, interfaceName: "en0"), "a public address")
        XCTAssertFalse(NearbyLAN.inboundMayBeLAN(v4: [10, 0, 0, 1], isLinkLocalV6: false, interfaceName: "utun3"), "over a VPN")
        XCTAssertTrue(NearbyLAN.inboundMayBeLAN(v4: nil, isLinkLocalV6: true, interfaceName: "en0"))
        XCTAssertFalse(NearbyLAN.inboundMayBeLAN(v4: nil, isLinkLocalV6: false, interfaceName: "en0"), "a global IPv6")
    }

    func testAddressOnlyForANearbyIPv4() {
        XCTAssertEqual(NearbyLAN.address(.hostPort(host: "192.168.43.7", port: 47821)), "192.168.43.7:47821")
        XCTAssertNil(NearbyLAN.address(.hostPort(host: "8.8.8.8", port: 47821)))
        XCTAssertNil(NearbyLAN.address(.hostPort(host: "fe80::1", port: 47821)))
        XCTAssertNil(NearbyLAN.address(nil))
    }
}
