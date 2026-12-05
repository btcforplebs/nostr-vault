import XCTest

/// F5: the Mac tab bar's relay icon ran a repeatForever pulse while the
/// window was open (32% CPU on 11-28). The icon keeps its colour and dot;
/// nothing on it loops.
final class MacTabBarPulseTests: XCTestCase {
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testTheRelayIconDoesNotLoop() throws {
        let tabBar = try String(contentsOf: appRoot.appendingPathComponent("HavenApp/Views/MenuBar/MenuBarView+TabBar.swift"),
                                encoding: .utf8)
        XCTAssertTrue(tabBar.contains("antenna.radiowaves.left.and.right"), "positive control: the icon is in this file")
        XCTAssertFalse(tabBar.contains("Motion.ambientPulse"))
        XCTAssertFalse(tabBar.contains("repeatForever"))
    }
}
