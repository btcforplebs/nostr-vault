import XCTest
@testable import MediaLogic

/// Tron's A2 (release check 2026-12-09): IPv6 forms that carry or tunnel to an
/// IPv4 address. Same cases as web-vault/test/thread-page-rebind.test.mjs.
final class PrivateHostGuardV6Tests: XCTestCase {
    private func blocked(_ s: String) -> Bool {
        guard let b = PrivateHostGuard.ipv6Bytes(s) else { XCTFail("unparsable \(s)"); return false }
        return PrivateHostGuard.isInternal(b)
    }

    func testIPv4CompatibleIsRefused() {
        for a in ["::7f00:1", "::127.0.0.1", "::a00:1", "::808:808", "::c0a8:101", "::1", "::"] {
            XCTAssertTrue(blocked(a), a)
        }
    }

    func testSixToFourIsRefused() {
        for a in ["2002:7f00:1::", "2002:c0a8:101::1", "2002:808:808::1"] { XCTAssertTrue(blocked(a), a) }
    }

    func testTeredoIsRefused() {
        // Client 127.0.0.1 inverted is 80ff:fffe.
        for a in ["2001::80ff:fffe", "2001:0:4136:e378:8000:63bf:3fff:fdd2", "2001:0:ffff::1"] {
            XCTAssertTrue(blocked(a), a)
        }
    }

    func testOtherRetiredAndTranslatedRangesAreRefused() {
        for a in ["::ffff:0:7f00:1", "::ffff:0:a00:1", "fec0::1", "feff:ffff::1",
                  "64:ff9b:1::7f00:1", "64:ff9b:1:ffff::1", "2001:db8::1"] {
            XCTAssertTrue(blocked(a), a)
        }
    }

    func testPublicNeighboursStillPass() {
        for a in ["2606:4700::1111", "2001:4860:4860::8888", "2001:1::1", "2003::1",
                  "64:ff9b:2::1", "::1:0:0:1", "64:ff9b::808:808"] {
            XCTAssertFalse(blocked(a), a)
        }
    }

    func testUrlsWithTheseHostsAreBlocked() {
        for s in ["http://[::7f00:1]/", "http://[::127.0.0.1]/", "http://[2002:c0a8:101::1]/",
                  "http://[2001::80ff:fffe]/"] {
            XCTAssertFalse(PrivateHostGuard.allows(URL(string: s)!), s)
        }
    }
}
