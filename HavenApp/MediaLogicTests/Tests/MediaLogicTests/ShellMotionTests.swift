import SwiftUI
import XCTest
@testable import MediaLogic

/// Dock hold menu, Post fan, Your space, iPad note column, account bubble.
final class ShellMotionTests: XCTestCase {
    private let pieces = ["HavenApp-iOS/Shell/DockHoldMenu.swift", "HavenApp-iOS/Shell/DockHoldMenuRow.swift",
                          "HavenApp-iOS/Shell/PostFanOverlay.swift", "HavenApp-iOS/Shell/PostFanButton.swift",
                          "HavenApp-iOS/Shell/Space/SpaceColumn.swift", "HavenApp-iOS/Shell/NoteSplitPane.swift",
                          "HavenApp/Views/Components/AccountSwitchFlash.swift"]

    func testOnTheEnginesSpring() {
        XCTAssertEqual(ShellMotion.open(reduced: false), Motion.isReduced ? .easeInOut(duration: 0.36)
                                                                          : .spring(response: 0.36, dampingFraction: 0.92))
        XCTAssertEqual(ShellMotion.travel(reduced: false), ShellMotion.open(reduced: false))
    }

    func testReduceMotionFadesAndNeverTravels() {
        XCTAssertEqual(ShellMotion.open(reduced: true), Motion.fade)
        XCTAssertNil(ShellMotion.travel(reduced: true))
        XCTAssertEqual(ShellMotion.scale(0.6, reduced: true), 1)
        XCTAssertEqual(ShellMotion.scale(0.6, reduced: false), 0.6)
    }

    /// The fan's dim is the app's fade; Android and web read the number.
    func testTheFansDimIsTheFade() {
        XCTAssertEqual(Motion.fade, .easeInOut(duration: PostFanLayout.dimFade))
    }

    func testATurnInTheMiddleIsKnown() {
        var clock = TurnClock()
        XCTAssertFalse(clock.starts(at: 10, length: 0.65), "the first move")
        XCTAssertTrue(clock.starts(at: 10.2, length: 0.65), "a second tap in the middle")
        XCTAssertTrue(clock.starts(at: 10.8, length: 0.65), "and a third")
        XCTAssertFalse(clock.starts(at: 11.5, length: 0.65), "at rest again")
    }

    func testNoSpeedsOfTheirOwn() throws {
        for path in pieces {
            let source = try MotionBarsSource.read(path)
            for speed in [".spring(", ".easeIn(", ".easeOut(", ".easeInOut(", ".linear(", "withAnimation {", "withAnimation(."] {
                XCTAssertFalse(source.contains(speed), "\(path): \(speed)")
            }
            XCTAssertFalse(source.contains(".transition(.move"), "\(path) slides under Reduce Motion")
            XCTAssertFalse(source.contains(".scale(scale:"), "\(path) grows under Reduce Motion")
        }
    }

    func testTheFanTurnsAllAtOnce() throws {
        let fan = try MotionBarsSource.read("HavenApp-iOS/Shell/PostFanOverlay.swift")
        XCTAssertTrue(fan.contains("if reduceMotion || turnedMidMove { return move }"))
    }

    /// One fade: the list's own, keyed by account. Animating the data too
    /// faded every row again and drew the old posts under the new account.
    func testAnAccountSwitchSwapsItsDataInOneStep() throws {
        let source = try MotionBarsSource.read("HavenApp/Services/Feed/FeedService+Lifecycle.swift")
        let start = try XCTUnwrap(source.range(of: "func handleAccountSwitch()"))
        let end = try XCTUnwrap(source.range(of: "// MARK: - Public API"))
        let body = source[start.upperBound..<end.lowerBound]
        XCTAssertFalse(body.contains("withAnimation("))
        let key = try XCTUnwrap(body.range(of: "loadedSnapshotNpub = newKey"))
        let restore = try XCTUnwrap(body.range(of: "restored = restoreSnapshot(forKey: newKey)"))
        XCTAssertFalse(body[key.upperBound..<restore.lowerBound].contains("await"))
    }

    /// The threaded cards are the view's own copy: dropped at the root, which
    /// is there even while the new account has no list yet.
    func testAnAccountSwitchDropsTheThreadedCards() throws {
        let root = try MotionBarsSource.read("HavenApp/Views/Feed/FeedView+RootContent.swift")
        let watch = try XCTUnwrap(root.range(of: ".onChange(of: feedService.loadedSnapshotNpub)"))
        XCTAssertTrue(root[watch.upperBound...].prefix(120).contains("regroupForFeedSwitch()"))
    }
}
