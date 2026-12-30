import XCTest
@testable import MediaLogic

final class TutorialCardPlacementTests: XCTestCase {
    private let phone = CGSize(width: 402, height: 780)

    private func frame(_ p: TutorialCardPlacement, _ height: CGFloat) -> CGRect {
        CGRect(x: p.origin.x, y: p.origin.y, width: p.width, height: min(height, TutorialCardPlacement.maxHeight(in: phone)))
    }

    func testBelowATargetAtTheTopAndAboveOneAtTheBottom() {
        let top = CGRect(x: 16, y: 10, width: 120, height: 44)
        let below = TutorialCardPlacement(anchor: top, cardHeight: 200, in: phone)
        XCTAssertEqual(below.tail?.edge, .top)
        XCTAssertGreaterThan(below.origin.y, top.maxY)

        let bottom = CGRect(x: 280, y: 640, width: 100, height: 48)
        let above = TutorialCardPlacement(anchor: bottom, cardHeight: 200, in: phone)
        XCTAssertEqual(above.tail?.edge, .bottom)
        XCTAssertLessThan(above.origin.y + 200, bottom.minY)
    }

    /// The wallet's card is taller than the room under it at large text, and
    /// Your Vault at Work's second target starts below the screen.
    func testAlwaysWholeOnScreen() {
        let targets: [CGRect?] = [nil, CGRect(x: 16, y: 90, width: 370, height: 420), CGRect(x: 16, y: 1400, width: 370, height: 200),
                                  CGRect(x: 16, y: -900, width: 370, height: 200), CGRect(x: 0, y: 0, width: 402, height: 780),
                                  CGRect(x: 100, y: 380, width: 200, height: 40)]
        for target in targets {
            for height: CGFloat in [120, 330, 700, 1200] {
                let card = frame(TutorialCardPlacement(anchor: target, cardHeight: height, in: phone), height)
                XCTAssertGreaterThanOrEqual(card.minY, TutorialCardPlacement.edgeMargin, "\(String(describing: target)) \(height)")
                XCTAssertLessThanOrEqual(card.maxY, phone.height - TutorialCardPlacement.edgeMargin, "\(String(describing: target)) \(height)")
                XCTAssertGreaterThanOrEqual(card.minX, 0)
                XCTAssertLessThanOrEqual(card.maxX, phone.width)
            }
        }
    }

    /// Room only on the far side of the middle: there, not over the target.
    func testUsesTheSideThatFits() {
        let target = CGRect(x: 16, y: 300, width: 370, height: 160)   // middle at 380 of 780
        let card = TutorialCardPlacement(anchor: target, cardHeight: 275, in: phone)
        XCTAssertFalse(frame(card, 275).intersects(target))
        XCTAssertNotNil(card.tail)
    }

    func testNoTailOverItsTarget() {
        let target = CGRect(x: 16, y: 90, width: 370, height: 500)
        XCTAssertNil(TutorialCardPlacement(anchor: target, cardHeight: 400, in: phone).tail)
    }
}
