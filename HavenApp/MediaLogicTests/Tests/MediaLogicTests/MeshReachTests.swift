import XCTest
@testable import MediaLogic

/// My Devices says "through a public seed" or "your network blocks the mesh"
/// instead of a plain Offline (Android MeshReachTest).
final class MeshReachTests: XCTestCase {
    let box = "npub1box", phone = "npub1phone", seed = "npub1seed"

    func testASessionWithoutADirectLinkIsTheSeedRoute() {
        XCTAssertEqual(MeshReach.of(box, peers: [seed], sessions: [box], blocked: false), .seed)
        XCTAssertEqual(MeshReach.seed.rowLine?.text, "On the mesh through a public seed · slower")
        XCTAssertEqual(MeshReach.seed.rowLine?.on, true)
        XCTAssertTrue(MeshReach.seed.reached)
    }

    func testADirectLinkWins() {
        XCTAssertEqual(MeshReach.of(box, peers: [box], sessions: [box], blocked: false), .direct)
        XCTAssertNil(MeshReach.direct.rowLine, "the advert row says it")
    }

    func testNothingLinkedAfter30sWithSeedsOnIsABlockedNetwork() {
        XCTAssertTrue(MeshReach.blocked(running: true, publicSeeds: true, uptime: 30, peers: []))
        XCTAssertFalse(MeshReach.blocked(running: true, publicSeeds: true, uptime: 29, peers: []), "still starting")
        XCTAssertFalse(MeshReach.blocked(running: true, publicSeeds: true, uptime: 99, peers: [seed]), "a seed linked")
        XCTAssertFalse(MeshReach.blocked(running: true, publicSeeds: false, uptime: 99, peers: []), "seeds off")
        XCTAssertFalse(MeshReach.blocked(running: false, publicSeeds: true, uptime: 99, peers: []))
        XCTAssertEqual(MeshReach.of(phone, peers: [], sessions: [], blocked: true), .blocked)
        XCTAssertEqual(MeshReach.blocked.rowLine?.text, "Your network blocks the mesh (UDP)")
        XCTAssertEqual(MeshReach.of(phone, peers: [seed], sessions: [], blocked: false), .none)
        XCTAssertNil(MeshReach.none.rowLine, "Offline from the advert, as before")
    }

    func testStatusLineSaysABlockedNetwork() {
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: true, running: true, inReach: 0, total: 2, blocked: true),
                       "On · your network blocks the mesh (UDP)")
        XCTAssertEqual(MeshDevicesLogic.statusLine(enabled: true, running: true, inReach: 1, total: 2),
                       "On · 1 of 2 devices in reach")
    }
}
