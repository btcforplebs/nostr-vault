import XCTest

/// Minibits fixes (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md, Logen 2026-12-11),
/// now with Zeus recommended (NV_ZEUS_NWC_FIT_2026_12_13.md): the 6 Zeus tutorial
/// cards, "Paste link from Zeus", and for an old Minibits link "Waking up Minibits…" for
/// up to 45 s, and a refused link that never answered. The link names a random
/// wallet key on relay.minibits.cash, so nothing ever answers and nothing is paid.
/// Stills go to `TEST_RUNNER_TOPBAR_SHOTS`.
final class MinibitsFixesTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var npub: String { env["TOPBAR_NPUB"] ?? "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6" }
    private var shots: String? { env["TOPBAR_SHOTS"] }

    func testTutorialPasteAndRefusedSleepingLink() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        finishSetup(app)
        openWallet(app)

        // The Wallet Connect tutorial: 6 cards, ends at Connected (no test zap).
        // It shows once per install: a second run goes straight to the card.
        let titles = ["Zaps need a wallet", "Set up Zeus", "Add some sats", "Make the connection", "Keep Zeus listening", "Paste it here"]
        let tutorialShown = app.staticTexts[titles[0]].waitForExistence(timeout: 10)
        for (i, title) in titles.enumerated() where tutorialShown {
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 15), "card \(i + 1) \(title)")
            sleep(1)
            shot("tutorial-\(i + 1)")
            app.buttons[i == titles.count - 1 ? "Done" : "Next"].firstMatch.tap()
        }
        sleep(1)
        XCTAssertTrue(app.buttons["Paste link from Zeus"].waitForExistence(timeout: 5))
        shot("empty")

        // A Minibits link whose wallet never answers (`TEST_RUNNER_TOPBAR_MB_LINK`, a random
        // wallet key on relay.minibits.cash). Typed into Other wallet: a sim under XCUITest
        // reads the pasteboard as empty, and both buttons run the same connect test.
        let link = try XCTUnwrap(env["TOPBAR_MB_LINK"], "set TEST_RUNNER_TOPBAR_MB_LINK")
        app.buttons["Other wallet"].firstMatch.tap(); sleep(1)
        let field = app.textFields["Wallet Connect link"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText(link)
        app.buttons["Connect"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Minibits can take up to 45 seconds to wake up. Keep this screen open."].waitForExistence(timeout: 10))
        sleep(2)
        shot("waking")
        let refused = app.staticTexts["Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."]
        XCTAssertTrue(refused.waitForExistence(timeout: 60))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Connected through'")).firstMatch.exists, "not linked")
        shot("refused")
    }

    /// Needs a Minibits link + a saved balance seeded before launch
    /// (`TEST_RUNNER_TOPBAR_MINIBITS_LINKED=1`): the balance shows as
    /// Spendable, and a read that times out keeps it with its age.
    func testLinkedKeepsLastBalance() throws {
        try XCTSkipIf(env["TOPBAR_MINIBITS_LINKED"] == nil, "seed a Minibits link and balance first")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        finishSetup(app)
        openWallet(app)
        XCTAssertTrue(app.staticTexts["Spendable"].waitForExistence(timeout: 15))
        sleep(2)
        shot("linked-reading")
        let timedOut = app.staticTexts["Minibits didn't answer. Open Minibits, then pull to refresh."]
        XCTAssertTrue(timedOut.waitForExistence(timeout: 50))
        shot("linked-timed-out")
    }

    private func finishSetup(_ app: XCUIApplication) {
        for _ in 0..<3 {
            let enter = app.buttons["Enter"].firstMatch
            if enter.exists && enter.isHittable { enter.tap(); sleep(4) }
            if app.buttons["Profile"].firstMatch.exists { return }
            FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: npub)
        }
    }

    private func openWallet(_ app: XCUIApplication) {
        for label in ["Skip", "Not now"] {
            let b = app.buttons[label].firstMatch
            if b.exists && b.isHittable { b.tap(); sleep(1) }
        }
        let profile = app.buttons["Profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 30), "no Profile tab")
        profile.tap(); sleep(2)
        let bolt = app.buttons["Wallet"].firstMatch
        if !bolt.waitForExistence(timeout: 20) { shot("debug-no-wallet") }
        XCTAssertTrue(bolt.exists, "no Wallet button on the profile")
        bolt.tap(); sleep(2)
    }

    private func shot(_ name: String) {
        guard let shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(shots)/minibits-\(name).png"))
    }
}
