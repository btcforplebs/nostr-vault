import XCTest

/// Settings that did nothing, or looked saved when they weren't, now say so
/// and offer a way on. The screens can't be built here, so these read the
/// source.
final class SettingsSaysWhyTests: XCTestCase {

    func testAnImportTheKeychainRefusesChangesNothing() throws {
        let body = try part(of: "Services/ConfigService.swift", from: "func setCredential(nsec: String", to: "\n    }\n")
        let stored = try XCTUnwrap(body.range(of: "guard CredentialStore.storePassword(password, forNpub: npub) else { throw"))
        let saved = try XCTUnwrap(body.range(of: "config.accountCredentials[npub] = "))
        XCTAssertLessThan(stored.lowerBound, saved.lowerBound)
        for page in ["Views/Settings/ImportKeySheetView.swift", "Views/MenuBar/AccountSwitcherView.swift"] {
            XCTAssertTrue(try source(page).contains("importError = refused.localizedDescription"), page)
        }
    }

    func testRevealKeySaysWhenThereIsNoPasscode() throws {
        let body = try part(of: "Views/Settings/AccountDetailView.swift", from: "private func authenticateAndReveal()", to: "\n    }\n")
        XCTAssertTrue(body.contains("(error as? LAError)?.code == .passcodeNotSet"))
        // Only a successful unlock shows the key.
        XCTAssertEqual(body.components(separatedBy: "onRevealKey()").count, 2)
        XCTAssertTrue(body.contains("if success {\n                    onRevealKey()"))
    }

    func testDeniedNotificationsAreSaid() throws {
        let page = try source("Views/PushNotificationSettingsView.swift")
        XCTAssertTrue(page.contains("enablePushNotifications && push.isDenied {"))
        XCTAssertTrue(page.contains(".onAppear { push.refreshDenied() }"))
        XCTAssertTrue(page.contains("if phase == .active { push.refreshDenied() }"))
    }

    func testTheScannerLeadsToSettingsWhenTheCameraIsOff() throws {
        let body = try part(of: "Views/QRScannerView.swift", from: "private func setupCamera() {", to: "\n    }\n")
        let denied = try XCTUnwrap(body.range(of: "access == .denied"))
        let camera = try XCTUnwrap(body.range(of: "AVCaptureDevice.default(for: .video)"))
        XCTAssertLessThan(denied.lowerBound, camera.lowerBound)
        XCTAssertTrue(body.contains("settingsButton.isHidden = access == .restricted"))
    }

    func testListsThatDidNotLoadCanBeTriedAgain() throws {
        XCTAssertTrue(try source("Views/Devices/DesktopVaultListedSection.swift").contains("Button(\"Try Again\", action: onRetry)"))
        XCTAssertTrue(try source("Views/Devices/DevicePage.swift").contains("onRetry: { Task { await loadLists() } }"))
    }

    func testATypedAddressIsPublishedOnceFinished() throws {
        let page = try source("Views/Devices/MacOtherMeshAppSection.swift")
        XCTAssertTrue(page.contains(".onSubmit { publishTyped() }"))
        XCTAssertTrue(page.contains("if !now { publishTyped() }"))
        let body = try part(of: "Views/Devices/MacOtherMeshAppSection.swift", from: "private func publishTyped()", to: "\n    }\n")
        // Half an address, or the same one again, publishes nothing.
        XCTAssertTrue(body.contains("typed != publishedNpub, typed.isEmpty || NpubValidation.typedNpub(typed) != nil"))
    }

    func testAPairingKeepsAnsweringAfterItsScreenCloses() throws {
        let stop = try part(of: "Views/Pairing/PairDeviceFlow.swift", from: "private func stopRelays() {", to: "\n    }\n")
        XCTAssertTrue(stop.contains("if session != nil, case .linked = step { hello?.stopAfterResends() } else { hello?.stop() }"))
        let reset = try part(of: "Views/Pairing/PairDeviceFlow.swift", from: "private func reset() {", to: "\n    }\n")
        let relays = try XCTUnwrap(reset.range(of: "stopRelays()"))
        let session = try XCTUnwrap(reset.range(of: "session = nil"))
        XCTAssertLessThan(relays.lowerBound, session.lowerBound)
    }

    private func part(of path: String, from start: String, to end: String) throws -> String {
        let src = try source(path)
        let from = try XCTUnwrap(src.range(of: start), start)
        let rest = src[from.upperBound...]
        return String(rest[..<(try XCTUnwrap(rest.range(of: end))).lowerBound])
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
