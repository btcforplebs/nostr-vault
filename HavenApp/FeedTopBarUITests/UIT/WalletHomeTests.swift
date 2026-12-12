import XCTest

/// The one Wallet screen (plan RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md
/// §2): Profile › Wallet, connect an NWC link, zap switch turns on by itself,
/// Settings › Wallet & Zaps opens the same screen, Appearance has no "Post
/// buttons", and the link survives quitting. Read-only throwaway npub; the
/// NWC link must point at a test wallet (`TEST_RUNNER_TOPBAR_NWC`), never a
/// real one. See README.md.
final class WalletHomeTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var npub: String { env["TOPBAR_NPUB"] ?? "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6" }
    private var nwc: String { env["TOPBAR_NWC"] ?? "" }
    private var shots: String? { env["TOPBAR_SHOTS"] }

    func testOneWalletScreen() throws {
        try XCTSkipIf(nwc.isEmpty, "set TEST_RUNNER_TOPBAR_NWC to a test wallet's link")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        finishSetup(app)

        // 1. Profile › Wallet, nothing linked: connect card, Zaps greyed.
        openWallet(app)
        XCTAssertTrue(app.staticTexts["YOUR OWN WALLET"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connect a wallet to zap."].exists, "Zaps card should say how to start")
        XCTAssertFalse(app.staticTexts["BUILT-IN WALLET"].exists, "no Cashu card without a built-in wallet")
        let zapSwitch = app.switches["Zap buttons on posts"].firstMatch
        XCTAssertTrue(zapSwitch.exists)
        XCTAssertFalse(zapSwitch.isEnabled, "the switch waits for a wallet")
        shot("1-empty")

        // 2. A link that isn't NWC is refused before any network call.
        // Any wallet but Minibits sits under "Other wallet".
        app.buttons["Other wallet"].firstMatch.tap(); sleep(1)
        let field = app.textFields["Wallet Connect link"].firstMatch
        field.tap(); field.typeText("lnbc1notawallet")
        app.buttons["Connect"].firstMatch.tap(); sleep(1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH \"That isn't a Wallet Connect link\"")).firstMatch.exists)
        shot("2-not-a-link")

        // 3. The test wallet answers get_balance: linked, switch turned on once.
        clear(field)
        field.typeText(nwc)
        app.buttons["Connect"].firstMatch.tap()
        let connected = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Connected through'")).firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 30), "the test wallet should connect")
        sleep(2)
        XCTAssertEqual(app.switches["Zap buttons on posts"].firstMatch.value as? String, "1",
                       "the first wallet turns zap buttons on")
        XCTAssertTrue(app.staticTexts["Your own wallet"].exists, "pays from the NWC wallet")
        shot("3-linked")

        // 4. Default amount: a preset is saved.
        app.buttons["500 sats"].firstMatch.tap(); sleep(1)
        XCTAssertTrue(app.staticTexts["500 sats"].exists)
        // A 17-digit "Other" (Tron #3487) is refused, not a crash.
        let other = app.textFields["Other amount in sats"].firstMatch
        other.tap(); other.typeText("99999999999999999")
        app.staticTexts["ZAPS"].firstMatch.tap(); sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "the app should still be running")
        XCTAssertTrue(app.staticTexts["500 sats"].exists, "an over-cap amount is not saved")
        shot("4-amount-500")

        // 5. One tap deeper: connection + backup.
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Connection & backup'")).firstMatch.tap(); sleep(2)
        XCTAssertTrue(app.buttons["Disconnect"].firstMatch.waitForExistence(timeout: 10))
        shot("5-connection")
        app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1)
        app.buttons["Close"].firstMatch.tap(); sleep(1)

        // 6. Settings › Wallet & Zaps opens the same screen.
        app.buttons["Settings"].firstMatch.tap(); sleep(2)
        let row = app.buttons["Wallet & Zaps"].firstMatch
        if !row.exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings should have one Wallet & Zaps row")
        shot("6-settings-row")
        row.tap(); sleep(2)
        XCTAssertTrue(app.staticTexts["ZAPS"].waitForExistence(timeout: 10))
        shot("7-settings-wallet")
        app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1)

        // 7. Appearance has no Post buttons any more.
        let appearance = app.buttons["Appearance"].firstMatch
        if !appearance.exists { app.swipeDown(); sleep(1) }
        if appearance.waitForExistence(timeout: 5) {
            appearance.tap(); sleep(2)
            app.swipeUp(); sleep(1)
            XCTAssertFalse(app.staticTexts["Post buttons"].exists, "Post buttons moved to the Wallet screen")
            shot("8-appearance")
        }

        // 8. Quit like a user, come back: the link is still there.
        XCUIDevice.shared.press(.home); sleep(3)
        app.terminate(); sleep(2)
        app.launch(); sleep(6)
        finishSetup(app)
        openWallet(app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Connected through'")).firstMatch
            .waitForExistence(timeout: 15), "the link pasted on the Profile path survives quitting")
        shot("9-after-relaunch")
    }

    /// NWC only (Logen 2026-12-11): Minibits first with Get + Connect,
    /// other wallets folded below, no built-in wallet set-up anywhere.
    func testMinibitsFirstNoBuiltInSetUp() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        finishSetup(app)
        openWallet(app)
        XCTAssertTrue(app.staticTexts["Minibits"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["RECOMMENDED"].exists)
        XCTAssertTrue(app.buttons["Get Minibits"].exists || app.links["Get Minibits"].exists)
        XCTAssertTrue(app.buttons["Paste link from Minibits"].exists)
        XCTAssertTrue(app.buttons["Other wallet"].exists)
        XCTAssertFalse(app.textFields["Wallet Connect link"].exists, "other wallets start folded")
        XCTAssertFalse(app.staticTexts["BUILT-IN WALLET"].exists, "no built-in wallet card or Set up")
        XCTAssertFalse(app.buttons["Set up"].exists)
        shot("minibits-1-wallet")
        app.buttons["Other wallet"].firstMatch.tap(); sleep(1)
        XCTAssertTrue(app.textFields["Wallet Connect link"].waitForExistence(timeout: 5))
        shot("minibits-2-other-open")
        app.buttons["Paste link from Minibits"].firstMatch.tap(); sleep(1)
        shot("minibits-3-paste-empty")
    }

    /// A built-in wallet made before NWC-only keeps a drain-only card.
    /// Needs a wallet.json with sats seeded into the sim's container for the
    /// test npub (TEST_RUNNER_TOPBAR_CASHU_SEEDED=1); never a real wallet.
    func testDrainOnlyBuiltInWallet() throws {
        try XCTSkipIf(env["TOPBAR_CASHU_SEEDED"] == nil, "seed a built-in wallet first")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        finishSetup(app)
        openWallet(app)
        XCTAssertTrue(app.staticTexts["BUILT-IN WALLET"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Set up"].exists)
        let out = app.buttons["Move your sats out"].firstMatch
        XCTAssertTrue(out.exists)
        shot("drain-1-card")
        out.tap(); sleep(2)
        XCTAssertTrue(app.buttons["Send to my wallet"].waitForExistence(timeout: 5))
        shot("drain-2-move-out")
    }

    // MARK: - Driving

    private func finishSetup(_ app: XCUIApplication) {
        for _ in 0..<3 {
            let enter = app.buttons["Enter"].firstMatch
            if enter.exists && enter.isHittable { enter.tap(); sleep(4) }
            if app.buttons["Profile"].firstMatch.exists { return }
            FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: npub)
        }
    }

    private func clearPopups(_ app: XCUIApplication) {
        for label in ["Skip", "Not now"] {
            for _ in 0..<3 {
                let b = app.buttons[label].firstMatch
                if b.exists && b.isHittable { b.tap(); sleep(1) } else { break }
            }
        }
    }

    private func openWallet(_ app: XCUIApplication) {
        clearPopups(app)
        let profile = app.buttons["Profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 30), "no Profile tab")
        profile.tap(); sleep(2)
        let bolt = app.buttons["Wallet"].firstMatch
        XCTAssertTrue(bolt.waitForExistence(timeout: 20), "no Wallet button on the profile")
        bolt.tap(); sleep(2)
        clearPopups(app)
    }

    private func clear(_ field: XCUIElement) {
        field.tap()
        let text = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 2))
    }

    private func shot(_ name: String) {
        guard let shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(shots)/wallet-\(name).png"))
    }
}
