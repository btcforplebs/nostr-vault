import XCTest
@testable import MediaLogic

/// The FIPS path stays off until the engine's call grants land (F1 + F2):
/// every call is STUN-only, whatever the peer sends.
final class CallPathTests: XCTestCase {
    let tag = NIPACFipsTag(deviceNpub: "npub1device", signature: "sig")

    func testSwitchIsOffAndEveryCallIsStunOnly() {
        XCTAssertFalse(CallPath.fipsSwitch)
        XCTAssertEqual(CallPath.pick(localFipsReady: true, remote: tag), .stunOnly)
    }

    func testFipsOnlyWithSwitchEngineAndAVerifiedTag() {
        XCTAssertEqual(CallPath.pick(switchOn: true, localFipsReady: true, remote: tag), .fips(deviceNpub: "npub1device"))
        XCTAssertEqual(CallPath.pick(switchOn: true, localFipsReady: false, remote: tag), .stunOnly)
        XCTAssertEqual(CallPath.pick(switchOn: true, localFipsReady: true, remote: nil), .stunOnly, "web and other NIP-AC apps")
    }
}
