import XCTest

/// A post whose remote signer misses the request is asked again quietly
/// (Meshign thread e5c1199a step 3). Needs a sim set up with a bunker
/// account (see README, "Signer retry"); a script holds the bunker down.
///
/// - `TEST_RUNNER_SIGNRETRY_MODE=late`: the bunker comes back after the
///   first try missed; the post must land with no error.
/// - `TEST_RUNNER_SIGNRETRY_MODE=cancel`: Cancel while it is still trying;
///   the composer says nothing was sent and keeps the text.
/// - `TEST_RUNNER_SIGNRETRY_TEXT`: the note's text (unique per run).
/// - `TEST_RUNNER_SIGNRETRY_SHOTS`: a folder for screenshots; `retrying.png`
///   there tells the script the app is in the "still trying" state.
final class SignerRetryTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var shots: String? { env["SIGNRETRY_SHOTS"] ?? env["TEST_RUNNER_SIGNRETRY_SHOTS"] }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func stillTrying(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Still trying your signer' OR label CONTAINS 'Still trying.'")).firstMatch
    }

    func testMissedSignIsRetried() throws {
        let mode = env["SIGNRETRY_MODE"] ?? env["TEST_RUNNER_SIGNRETRY_MODE"] ?? "late"
        let text = env["SIGNRETRY_TEXT"] ?? env["TEST_RUNNER_SIGNRETRY_TEXT"] ?? "signretry \(Date().timeIntervalSince1970)"
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.activate()
        sleep(8)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Don’t Allow", "Don't Allow"] {
            let b = springboard.buttons[label].firstMatch
            if b.exists { b.tap(); sleep(1) }
        }
        for label in ["Not now", "Skip", "Done", "OK", "Continue"] {
            let b = app.buttons[label].firstMatch
            if b.exists && b.isHittable { b.tap(); sleep(1) }
        }

        let fab = app.buttons.matching(NSPredicate(format: "label == 'Post' OR label == 'Compose new post'")).firstMatch
        XCTAssertTrue(fab.waitForExistence(timeout: 60), "no compose button")
        if let dir = shots {
            try? app.debugDescription.write(toFile: dir + "/tree.txt", atomically: true, encoding: .utf8)
        }
        fab.tap()
        if !app.staticTexts["New Note"].waitForExistence(timeout: 5) {
            // The floating Post button, by where it sits (bottom right, over the tab bar).
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.86)).tap()
        }
        XCTAssertTrue(app.staticTexts["New Note"].waitForExistence(timeout: 15), "composer did not open")
        sleep(1)
        let editor = app.textViews.firstMatch
        if editor.exists { editor.tap() }
        app.typeText(text)
        shot("composed")
        // The composer's Post is the top one (the feed's Post button sits behind the sheet).
        let posts = app.buttons.matching(identifier: "Post").allElementsBoundByIndex.filter { $0.isHittable }
        let post = try XCTUnwrap(posts.min { $0.frame.minY < $1.frame.minY }, "no Post in the composer")
        post.tap()
        // The first try gets no answer (30 s relay deadline): it keeps trying.
        XCTAssertTrue(stillTrying(app).waitForExistence(timeout: 90), "never said it was still trying")
        XCTAssertFalse(app.alerts.firstMatch.exists, "no error while it is still trying")
        shot("retrying")

        if mode == "cancel" {
            // The composer's own Cancel (top left) closes it; the retry's
            // Cancel is the one in the footer, lowest on screen.
            let cancels = app.buttons.matching(identifier: "Cancel").allElementsBoundByIndex.filter { $0.isHittable }
            let cancel = try XCTUnwrap(cancels.max { $0.frame.minY < $1.frame.minY }, "no Cancel for the retry")
            cancel.tap()
            let said = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'You stopped waiting for your signer'")).firstMatch
            XCTAssertTrue(said.waitForExistence(timeout: 10), "cancel must say nothing was sent")
            shot("cancelled")
            XCTAssertTrue(app.buttons["Try Again"].exists, "Try Again stays offered")
            // The script now lets the held bunker answer; the late answer
            // must not post or change anything here.
            sleep(40)
            XCTAssertTrue(said.exists, "the late answer was dropped")
            shot("after-late-answer")
            return
        }

        // The script brings the signer back; the next try lands.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.staticTexts["New Note"])
        waitForExpectations(timeout: 300)
        XCTAssertFalse(app.alerts.firstMatch.exists, "posted with no error")
        sleep(3)
        shot("posted")
    }
}
