import XCTest
@testable import MediaLogic

/// V-A7: after a switch, the read still running for the account left must
/// not hold back the new account's read.
final class AccountReadSlotTests: XCTestCase {
    func testSwitchMidReadLetsTheNewAccountRead() {
        var slot = AccountReadSlot()
        XCTAssertTrue(slot.arrive("a"))
        slot.start()
        XCTAssertFalse(slot.isDue(reuseFor: 60))
        XCTAssertTrue(slot.arrive("b"))
        XCTAssertTrue(slot.isDue(reuseFor: 60))
        slot.start()
        // The old account's read ends: its answer is not shown, and the new
        // read is still the one running.
        XCTAssertFalse(slot.finish(for: "a"))
        XCTAssertTrue(slot.running)
        XCTAssertTrue(slot.finish(for: "b"))
        XCTAssertFalse(slot.running)
    }

    func testSameAccountKeepsItsAgeAndRunningRead() {
        var slot = AccountReadSlot()
        _ = slot.arrive("a")
        let t0 = Date()
        slot.start(now: t0)
        XCTAssertFalse(slot.arrive("a"))
        XCTAssertFalse(slot.isDue(now: t0.addingTimeInterval(120), reuseFor: 60))
        XCTAssertTrue(slot.isDue(now: t0, reuseFor: 60, force: true))
        XCTAssertTrue(slot.finish(for: "a"))
        XCTAssertFalse(slot.isDue(now: t0.addingTimeInterval(30), reuseFor: 60))
        XCTAssertTrue(slot.isDue(now: t0.addingTimeInterval(60), reuseFor: 60))
    }
}
