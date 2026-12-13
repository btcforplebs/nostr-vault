import XCTest

/// M10 (Logen 2026-12-13): a linked Wallet Connect link with `lud16=` shows
/// "Receive zaps in this wallet?" on the wallet card. Needs a THROWAWAY signing
/// account and a seeded link whose relays go nowhere (`TEST_RUNNER_TOPBAR_LUD16=1`,
/// see README): Use it then can't read the profile, so nothing is published.
/// Not now hides the offer. Stills go to `TEST_RUNNER_TOPBAR_SHOTS`.
final class WalletLightningAddressTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var shots: String? { env["TOPBAR_SHOTS"] }

    func testOfferUseItAndNotNow() throws {
        try XCTSkipIf(env["TOPBAR_LUD16"] == nil, "seed a throwaway signer + a link with lud16 first")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        for label in ["Skip", "Not now", "Enter"] {
            let b = app.buttons[label].firstMatch
            if b.waitForExistence(timeout: 2) && b.isHittable { b.tap(); sleep(1) }
        }
        let profile = app.buttons["Profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 30), "no Profile tab")
        profile.tap(); sleep(2)
        app.buttons["Wallet"].firstMatch.tap(); sleep(2)
        let tutorialDone = app.buttons["Done"].firstMatch
        while app.buttons["Next"].firstMatch.exists { app.buttons["Next"].firstMatch.tap(); sleep(1) }
        if tutorialDone.exists { tutorialDone.tap(); sleep(1) }

        XCTAssertTrue(app.staticTexts["Receive zaps in this wallet?"].waitForExistence(timeout: 15))
        sleep(2)
        shot("offer")

        app.buttons["Use it"].firstMatch.tap()
        sleep(1)
        shot("saving")
        // Only the app's own relay can answer: either it can't read the profile
        // (nothing published) or the change lands on that local relay alone.
        let failed = app.staticTexts["Couldn't load your current profile from the relays. Nothing was changed; try again."]
        let saved = app.staticTexts["me@zeuspay.com is your lightning address now."]
        XCTAssertTrue(failed.waitForExistence(timeout: 60) || saved.exists)
        shot(saved.exists ? "saved" : "not-published")
        if saved.exists { return }

        app.buttons["Not now"].firstMatch.tap()
        sleep(1)
        XCTAssertFalse(app.staticTexts["Receive zaps in this wallet?"].exists)
        shot("not-now")
    }

    private func shot(_ name: String) {
        guard let shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(shots)/lud16-\(name).png"))
    }
}
