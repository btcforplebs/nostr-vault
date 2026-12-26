import XCTest

/// Both background wakes tell the relay it is off screen before anything
/// starts it (battery review 12-24, cause 4), and opening the app undoes it.
final class BackgroundWakeOffScreenTests: XCTestCase {
    private func order(in wake: String, _ first: String, before second: String) throws {
        let a = try XCTUnwrap(wake.range(of: first), first), b = try XCTUnwrap(wake.range(of: second), second)
        XCTAssertLessThan(a.lowerBound, b.lowerBound)
    }

    func testBothWakesSayOffScreenFirst() throws {
        let app = "../HavenApp-iOS/AppDelegate.swift"
        let refresh = try AppSource.part(of: app, from: "static func handleAppRefreshTask", to: "announceFeedActivityIfWanted()")
        try order(in: refresh, "tellRelayOffScreen()", before: "FeedService.shared.refresh()")
        try order(in: refresh, "tellRelayOffScreen()", before: "await ensureRelayRunning")
        let processing = try AppSource.part(of: app, from: "private static func handleBackgroundProcessingTask", to: "wake.complete(success: true)")
        try order(in: processing, "tellRelayOffScreen()", before: "await ensureRelayRunning")
    }

    func testOnlyWithTheAppInTheBackground() throws {
        let tell = try AppSource.part(of: "../HavenApp-iOS/AppDelegate.swift", from: "private static func tellRelayOffScreen", to: "\n    }")
        XCTAssertTrue(tell.contains("applicationState == .background { SetAppForegroundC(0) }"))
    }

    func testOpeningTheAppSaysOnScreen() throws {
        let enter = try AppSource.part(of: "../HavenApp-iOS/SceneDelegate.swift", from: "func sceneWillEnterForeground", to: "func sceneDidEnterBackground")
        XCTAssertTrue(enter.contains("SetAppForegroundC(1)"))
    }
}
