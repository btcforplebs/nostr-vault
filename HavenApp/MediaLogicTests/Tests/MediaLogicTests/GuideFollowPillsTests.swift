import XCTest
@testable import MediaLogic

final class GuideFollowPillsTests: XCTestCase {
    func testAuthorsOnceEachInOrderNeverYouCappedAtThree() {
        XCTAssertEqual(GuideFollowPills.authors(["a", "me", "a", "b", "", "c", "d"], self: "me"), ["a", "b", "c"])
    }

    func testLabelsMatchAndroid() {
        XCTAssertEqual(GuideFollowPills.label("Jordan", following: false), "+ Follow Jordan")
        XCTAssertEqual(GuideFollowPills.label("Jordan", following: true), "✓ Following Jordan")
    }

    /// Apple-10: Follow moved while the card filled in. Nothing that loads
    /// late may sit above it.
    func testFollowSitsAboveEverythingThatLoadsLate() {
        for pins in [true, false] {
            let slots = FeedProfileCardLayout.slots(pinsFullProfile: pins)
            guard let follow = slots.firstIndex(of: .follow) else { return XCTFail("no Follow") }
            XCTAssertEqual(Array(slots[..<follow]), [.header])
            for late in FeedProfileCardLayout.loadsLate {
                XCTAssertGreaterThan(slots.firstIndex(of: late) ?? -1, follow, "\(late) above Follow")
            }
        }
    }

    func testFullProfileButtonInlineOnlyWhenNotPinned() {
        XCTAssertFalse(FeedProfileCardLayout.slots(pinsFullProfile: true).contains(.fullProfile))
        XCTAssertTrue(FeedProfileCardLayout.slots(pinsFullProfile: false).contains(.fullProfile))
    }
}
