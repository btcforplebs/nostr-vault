import XCTest
@testable import MediaLogic

/// The vault off on purpose (Stop, or auto-start off and never started) is
/// never started on its own; one that went down on its own is failing and
/// keeps today's recovery. Uploads then skip the vault.
final class VaultOffChoiceTests: XCTestCase {
    private func off(running: Bool = false, booting: Bool = false, stopped: Bool = false,
                     autoStart: Bool = true, started: Bool = false) -> Bool {
        VaultOffChoice.isOff(running: running, booting: booting, stoppedByOwner: stopped,
                             autoStart: autoStart, startedThisSession: started)
    }

    func testAutoStartOffAtLaunchStaysOff() {
        XCTAssertTrue(off(autoStart: false))
    }

    func testAutoStartOnAtLaunchMayStart() {
        XCTAssertFalse(off(autoStart: true))
    }

    func testStopPressedStaysOffEvenWithAutoStartOn() {
        XCTAssertTrue(off(stopped: true, autoStart: true, started: true))
    }

    func testStartedByHandWithAutoStartOffThenDownIsFailingNotOff() {
        XCTAssertFalse(off(autoStart: false, started: true))
    }

    func testRunningOrBootingIsNeverOff() {
        XCTAssertFalse(off(running: true, stopped: true, autoStart: false))
        XCTAssertFalse(off(booting: true, autoStart: false))
    }

    func testOldConfigWithoutTheSwitchReadsAutoStartOn() throws {
        let json = try JSONSerialization.data(withJSONObject: ["hasCompletedSetup": true])
        XCTAssertTrue(try JSONDecoder().decode(HavenConfig.self, from: json).autoStartRelay)
    }

    func testUploadServersPreferTheConfiguredOnes() {
        XCTAssertEqual(VaultOffChoice.uploadServers(mirrors: ["https://a.example"], forwardTo: "https://b.example"),
                       ["https://a.example"])
    }

    func testUploadServersFallBackToTheOwnersPublicServer() {
        XCTAssertEqual(VaultOffChoice.uploadServers(mirrors: [], forwardTo: "https://b.example"), ["https://b.example"])
    }

    func testNoServerAtAllIsEmptyAndHasItsOwnMessage() {
        XCTAssertEqual(VaultOffChoice.uploadServers(mirrors: [], forwardTo: nil), [])
        XCTAssertTrue(MediaUploadOutcomeMessage.vaultOff(noServer: true).contains("still here"))
        XCTAssertTrue(MediaUploadOutcomeMessage.vaultOff(noServer: true).contains("no outside media server"))
        XCTAssertTrue(MediaUploadOutcomeMessage.vaultOff(noServer: false).contains("still here"))
    }
}
