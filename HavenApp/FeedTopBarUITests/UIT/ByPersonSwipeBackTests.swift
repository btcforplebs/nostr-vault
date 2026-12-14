import XCTest

/// By person: after tapping a person, a swipe in from the left edge goes
/// back to the people list, with the tapped row where it was on screen
/// (Logen 2026-12-14). A short swipe springs back and stays on the person.
/// Stills go to `TEST_RUNNER_TOPBAR_SHOTS`.
final class ByPersonSwipeBackTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var npub: String { env["TOPBAR_NPUB"] ?? "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6" }
    private var app: XCUIApplication!

    func testEdgeSwipeReturnsToTheListWhereItWas() throws {
        app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: npub)
        dismissTips()
        // Following first, so its notes load, then By person groups them.
        _ = FeedUITestDriving.pick("Following", in: app)
        dismissTips()
        sleep(20)
        if !FeedUITestDriving.pick("By person", in: app) { pickFromMoreFeeds("By person") }
        XCTAssertTrue(FeedUITestDriving.feedPicker(app).label.contains("By person"), "By person not picked")
        dismissTips()
        let rows = app.buttons.matching(identifier: "byPerson.row")
        var waited = 0
        while rows.count < 12 && waited < 240 {
            sleep(5); waited += 5
            if waited % 30 == 0 { app.swipeDown(velocity: .slow) }  // pull to refresh
        }
        XCTAssertGreaterThanOrEqual(rows.count, 12, "people list never filled")

        // Scroll down a bit, so "the same spot" is not just the top.
        app.swipeUp(velocity: .slow)
        sleep(3)
        let window = app.windows.firstMatch.frame
        guard let target = (0..<rows.count).lazy.map({ rows.element(boundBy: $0) })
            .first(where: { $0.isHittable && $0.frame.minY > window.height * 0.45 }) else {
            return XCTFail("no row in the lower half")
        }
        // "Name, 3 new" until opened; just "Name" after.
        let name = target.label.components(separatedBy: ", ").first ?? target.label
        let before = target.frame.minY
        shot("0-list")
        print("BYPERSON tap '\(name)' at y=\(before)")
        target.tap()
        let back = app.buttons["byPerson.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "person did not open")
        sleep(2)
        shot("1-person")

        // A short slow swipe from the edge: springs back, still on the person.
        edgeDrag(to: 0.2, seconds: 0.8)
        sleep(2)
        XCTAssertTrue(back.exists, "a short swipe went back")

        // A full swipe from the edge: back on the list.
        edgeDrag(to: 0.85, seconds: 0.4)
        sleep(3)
        shot("2-back")
        XCTAssertFalse(back.exists, "edge swipe did not go back")
        let row = rows.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ", ")).firstMatch
        XCTAssertTrue(row.exists, "tapped row not on the list")
        let after = row.frame.minY
        print("BYPERSON back '\(name)' at y=\(after) (was \(before))")
        XCTAssertEqual(after, before, accuracy: 6, "row is not where it was")
    }

    /// A feed that is not starred: picker, More feeds, then the feed.
    private func pickFromMoreFeeds(_ feed: String) {
        FeedUITestDriving.feedPicker(app).tap(); sleep(2)
        app.buttons["More feeds"].firstMatch.tap(); sleep(2)
        let item = app.buttons[feed].firstMatch.exists ? app.buttons[feed].firstMatch : app.staticTexts[feed].firstMatch
        if item.exists { item.tap() }
        sleep(4)
    }

    private func dismissTips() {
        for _ in 0..<4 {
            let skip = app.buttons["Skip"].firstMatch
            guard skip.waitForExistence(timeout: 3), skip.isHittable else { return }
            skip.tap(); sleep(1)
        }
    }

    /// A finger from the very left edge, mid-height, to `x` (fraction of the width).
    private func edgeDrag(to x: CGFloat, seconds: TimeInterval) {
        let w = app.windows.firstMatch
        let start = w.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.55))
        let end = w.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.56))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(w.frame.width * x / seconds),
                    thenHoldForDuration: 0.05)
    }

    private func shot(_ name: String) {
        guard let dir = env["TOPBAR_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("byperson-swipe-\(name).png"))
    }
}
