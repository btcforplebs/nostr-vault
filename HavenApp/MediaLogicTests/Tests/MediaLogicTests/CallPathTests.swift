import XCTest
@testable import MediaLogic

/// The FIPS path (#2838 engine): only native ↔ native voice, only when both
/// sides tag and the other's proof checks out; otherwise STUN-only.
final class CallPathTests: XCTestCase {
    let tag = NIPACFipsTag(deviceNpub: "npub1device", signature: String(repeating: "ab", count: 64))

    func testSwitchIsOn() { XCTAssertTrue(CallPath.fipsSwitch) }

    func testMayOfferOnlyVoiceWithTheEngineUp() {
        let id = "550e8400-e29b-41d4-a716-446655440000"
        XCTAssertTrue(CallPath.mayOffer(engineReady: true, type: .voice, callId: id))
        XCTAssertFalse(CallPath.mayOffer(engineReady: false, type: .voice, callId: id))
        XCTAssertFalse(CallPath.mayOffer(engineReady: true, type: .video, callId: id), "video outgrows the mesh MTU")
        XCTAssertFalse(CallPath.mayOffer(switchOn: false, engineReady: true, type: .voice, callId: id))
        XCTAssertFalse(CallPath.mayOffer(engineReady: true, type: .voice, callId: "a\"b/é"), "a call-id every platform hashes the same")
    }

    func testPickNeedsBothTagsAndAVerifiedProof() {
        XCTAssertEqual(CallPath.pick(ownTagged: true, remote: tag, remoteVerified: true), .fips(deviceNpub: "npub1device"))
        XCTAssertEqual(CallPath.pick(ownTagged: false, remote: tag, remoteVerified: true), .stunOnly)
        XCTAssertEqual(CallPath.pick(ownTagged: true, remote: tag, remoteVerified: false), .stunOnly)
        XCTAssertEqual(CallPath.pick(ownTagged: true, remote: nil, remoteVerified: false), .stunOnly, "web and other NIP-AC apps")
    }
}
