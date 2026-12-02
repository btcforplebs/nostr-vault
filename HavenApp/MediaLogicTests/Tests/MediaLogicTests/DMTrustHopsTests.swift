import XCTest
@testable import MediaLogic

/// DM Requests: your WoT out to the Message Requests hop count (Logen 2026-12-02).
final class DMTrustHopsTests: XCTestCase {
    private let follow = String(repeating: "a", count: 64)
    private let web = String(repeating: "b", count: 64)
    private let ring3 = String(repeating: "c", count: 64)
    private let ring5 = String(repeating: "d", count: 64)

    private func trusted(_ hops: Int, rank: [String: Int]? = nil) -> Set<String> {
        DMTrust.trusted(hops: hops, follows: [follow.uppercased()], web: [web],
                        rankHops: rank ?? [web: 2, ring3: 3, ring5: 5])
    }

    func testOneHopIsYourFollowsOnly() {
        XCTAssertEqual(trusted(1), [follow])
    }

    func testTwoHopsAddsYourWeb() {
        XCTAssertEqual(trusted(2), [follow, web])
    }

    func testEachRingJoinsAtItsHop() {
        XCTAssertEqual(trusted(3), [follow, web, ring3])
        XCTAssertEqual(trusted(4), [follow, web, ring3])
        XCTAssertEqual(trusted(5), [follow, web, ring3, ring5])
    }

    func testNoRankFileStopsAtYourWeb() {
        XCTAssertEqual(trusted(5, rank: [:]), [follow, web])
    }

    func testOutOfRangeIsHeld() {
        XCTAssertEqual(trusted(0), trusted(1))
        XCTAssertEqual(trusted(9), trusted(5))
        XCTAssertEqual(DMTrust.hops(saved: nil), 2)
        XCTAssertEqual(DMTrust.hops(saved: 7), 2)
        XCTAssertEqual(DMTrust.hops(saved: 4), 4)
    }

    /// Outside the hop count is a request; answering still moves it to the inbox.
    func testOutsideGoesToRequests() {
        let set = trusted(2)
        XCTAssertFalse(DMTrust.isInbox(counterparty: ring3, youWrote: false, trusted: set, own: []))
        XCTAssertTrue(DMTrust.isInbox(counterparty: ring3, youWrote: true, trusted: set, own: []))
        XCTAssertTrue(DMTrust.isInbox(counterparty: ring3, youWrote: false, trusted: trusted(3), own: []))
    }
}
