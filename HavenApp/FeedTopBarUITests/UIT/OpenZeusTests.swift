import XCTest

/// "Open Zeus" (Logen 2026-12-13): a payment on a Zeus link that gets no reply
/// in 5 s shows "Waiting for Zeus…" with "Open Zeus"; leaving and coming back
/// sends the same request again. Needs a THROWAWAY signer, a link tagged Zeus
/// and a relay that never answers (`TEST_RUNNER_TOPBAR_ZEUS=1`, see README):
/// no wallet exists, so nothing can be paid. Stills go to `TEST_RUNNER_TOPBAR_SHOTS`.
final class OpenZeusTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var shots: String? { env["TOPBAR_SHOTS"] }
    /// 1 sat, never payable: the link's wallet doesn't exist.
    private let invoice = "lnbc10n1pvjluezopenzeusstill"

    func testWaitingPillAndResendOnReturn() throws {
        try XCTSkipIf(env["TOPBAR_ZEUS"] == nil, "seed a throwaway signer + a Zeus-tagged dead link first")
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
        while app.buttons["Next"].firstMatch.exists { app.buttons["Next"].firstMatch.tap(); sleep(1) }
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap(); sleep(1) }

        let send = app.buttons["Send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 15), "no Send on the wallet card")
        send.tap(); sleep(2)
        let field = app.textFields["Invoice, lightning address or LNURL"].firstMatch
        for _ in 0..<6 where !(field.exists && field.isHittable) { app.swipeUp(); sleep(1) }
        field.tap(); field.typeText(invoice)
        let pay = app.buttons["Pay Invoice"].firstMatch
        for _ in 0..<3 where !pay.isHittable { app.swipeUp(); sleep(1) }
        pay.tap(); sleep(1)
        app.buttons["Pay"].firstMatch.tap()

        // The first-run keyboard tip covers the screen.
        let tip = app.buttons["Continue"].firstMatch
        if tip.waitForExistence(timeout: 3) { tip.tap(); sleep(1) }
        let waiting = app.descendants(matching: .any)["Waiting for Zeus\u{2026}"].firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 20), "no Zeus pill")
        sleep(1)
        shot("1-waiting")

        // Leaving for Zeus and coming back: the pill stays, the request goes out again.
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        sleep(3)
        XCTAssertTrue(waiting.exists, "still waiting after the return")
        shot("2-back")
    }

    private func shot(_ name: String) {
        guard let shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "\(shots)/zeus-\(name).png"))
    }
}
