import XCTest

/// Logen 2026-12-14: the lightning address moved from Edit Profile to the
/// Wallet screen (top-left lightning button). Same THROWAWAY signer + dead
/// relays seed as `WalletLightningAddressTests` (`TEST_RUNNER_TOPBAR_LUD16=1`):
/// Save can't read the profile, so nothing is published. Stills go to
/// `TEST_RUNNER_TOPBAR_SHOTS`.
final class WalletLightningAddressCardTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment

    func testCardEditsAndEditProfileHasNoField() throws {
        try XCTSkipIf(env["TOPBAR_LUD16"] == nil, "seed a throwaway signer + dead relays first")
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

        // Edit Profile no longer shows it.
        let edit = app.buttons["Edit Profile"].firstMatch
        if edit.waitForExistence(timeout: 5) {
            edit.tap(); sleep(2)
            XCTAssertFalse(app.staticTexts["LIGHTNING"].exists)
            XCTAssertFalse(app.textFields["you@walletofsatoshi.com"].exists)
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists { cancel.tap() } else { app.swipeDown() }
            sleep(2)
        }

        app.buttons["Wallet"].firstMatch.tap(); sleep(2)
        while app.buttons["Next"].firstMatch.exists { app.buttons["Next"].firstMatch.tap(); sleep(1) }
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap(); sleep(1) }

        let field = app.textFields["Lightning address"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no Lightning Address field on the Wallet screen")
        field.tap()
        field.typeText("not an address")
        XCTAssertTrue(app.staticTexts["A lightning address looks like name@domain.com."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        field.clearAndType("me@zeuspay.com")
        XCTAssertTrue(app.buttons["Save"].firstMatch.isEnabled)

        app.buttons["Save"].firstMatch.tap()
        let failed = app.staticTexts["Couldn't load your current profile from the relays. Nothing was changed; try again."]
        XCTAssertTrue(failed.waitForExistence(timeout: 60), "Save must stop before publishing with no relay")
        shot("card-not-published")
    }

    private func shot(_ name: String) {
        guard let dir = env["TOPBAR_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(dir)/lud16-\(name).png"))
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        tap()
        if let value = value as? String, !value.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        typeText(text)
    }
}
