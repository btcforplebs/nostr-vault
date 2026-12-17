import XCTest

/// Threaded view "Show fewer replies" (Tom 12-16 expand hunt, nv-parity).
///
/// 1. Show fewer sits at the bottom of an expanded card, so the rows it
///    folds are above the screen: the whole card used to leave the screen
///    and the next posts took its place. Now its first line comes back.
/// 2. A reply opened in place that the fold hides used to stay the feed's
///    open note while hidden (holding back auto-load) and came back open on
///    the next Show. Now folding it away closes it.
///
/// Needs a live feed with a thread of 6+ replies on Following, e.g. a
/// read-only account on a well-followed npub (`TEST_RUNNER_FOLD_NPUB`).
/// Screenshots go to `TEST_RUNNER_FOLD_SHOTS` when set.
final class ThreadFoldTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")

    private func shot(_ name: String) {
        guard let dir = env["FOLD_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private func dismissPrompts() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for l in ["Allow", "Don’t Allow"] where sb.buttons[l].waitForExistence(timeout: 1) { sb.buttons[l].tap() }
        for _ in 0..<3 where app.buttons["Skip"].waitForExistence(timeout: 2) { app.buttons["Skip"].tap() }
    }

    private func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private var height: CGFloat { app.windows.firstMatch.frame.height }

    private func onScreen(_ e: XCUIElement) -> Bool {
        e.exists && e.frame.maxY > 0 && e.frame.minY < height
    }

    /// Thread lines (condensed rows) on screen, top to bottom.
    private func lines() -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "label CONTAINS ', '")).allElementsBoundByIndex
            .filter { $0.label.count > 30 && !$0.label.hasPrefix("Profile of") && $0.frame.height > 10 }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    private func openReplyBars() -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "label == 'Reply'")).allElementsBoundByIndex.filter { onScreen($0) }
    }

    private func fewerButton() -> XCUIElement? {
        app.buttons.matching(NSPredicate(format: "label == 'Show fewer replies'")).allElementsBoundByIndex
            .first { $0.isHittable }
    }

    /// Launches to the feed and scrolls to a "Show N earlier replies" with
    /// at least `minHidden` hidden replies in the upper part of the screen.
    private func launchToLongThread(minHidden: Int = 6) -> XCUIElement? {
        app.launch(); dismissPrompts()
        FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: env["FOLD_NPUB"]
            ?? "npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m")
        sleep(8); dismissPrompts()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005)).tap(); sleep(3)
        for _ in 0..<40 {
            let shows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show ' AND label CONTAINS 'earlier'"))
                .allElementsBoundByIndex
            if let e = shows.first(where: {
                $0.frame.minY > height * 0.1 && $0.frame.minY < height * 0.72
                    && (Int($0.label.split(separator: " ")[1]) ?? 0) >= minHidden
            }) { return e }
            app.swipeUp(velocity: .slow); sleep(2)
        }
        return nil
    }

    private func scrollToFewer() -> XCUIElement? {
        for _ in 0..<15 {
            if let f = fewerButton() { return f }
            app.swipeUp(velocity: .slow); sleep(1)
        }
        return nil
    }

    func testShowFewerKeepsCardOnScreen() throws {
        guard let show = launchToLongThread() else { throw XCTSkip("no thread with 6+ hidden replies in the feed") }
        let showLabel = show.label
        show.tap(); sleep(3)
        guard let fewer = scrollToFewer() else { return XCTFail("no Show fewer replies") }
        shot("fold-1-before")
        fewer.tap(); sleep(3)
        shot("fold-2-after")
        // The Show button sits right under the card's first line.
        let back = button(showLabel)
        XCTAssertTrue(onScreen(back), "after Show fewer, the folded card left the screen")
        XCTAssertLessThan(back.frame.minY, height * 0.6, "the folded card did not come back near the top")
    }

    func testFoldClosesHiddenOpenNote() throws {
        guard let show = launchToLongThread(minHidden: 3) else { throw XCTSkip("no thread with hidden replies in the feed") }
        let showLabel = show.label
        let before = Set(lines().map(\.label))
        show.tap(); sleep(3)
        guard let hidden = lines().first(where: {
            !before.contains($0.label) && $0.label.contains("level") && $0.isHittable
        }) else { return XCTFail("no reply the fold had hidden") }
        let f = hidden.frame
        hidden.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: f.width * 0.6, dy: min(f.height * 0.6, 40))).tap()
        sleep(3)
        XCTAssertEqual(openReplyBars().count, 1, "the tapped reply did not open in place")
        shot("open-1-open")
        guard let fewer = scrollToFewer() else { return XCTFail("no Show fewer replies") }
        fewer.tap(); sleep(3)
        for _ in 0..<8 where !onScreen(button(showLabel)) { app.swipeDown(velocity: .slow); sleep(1) }
        XCTAssertTrue(onScreen(button(showLabel)), "folded card not found")
        button(showLabel).tap(); sleep(3)
        shot("open-2-reexpanded")
        XCTAssertEqual(openReplyBars().count, 0, "the reply the fold hid came back still open")
    }
}
