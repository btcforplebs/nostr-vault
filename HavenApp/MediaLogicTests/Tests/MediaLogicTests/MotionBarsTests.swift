import SwiftUI
import XCTest
@testable import MediaLogic

enum MotionBarsSource {
    static func read(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}

@MainActor
private final class HandTicker: FrameTicking {
    var onFrame: (Double) -> Void = { _ in }
    private(set) var isRunning = false
    func start() { isRunning = true }
    func stop() { isRunning = false }
    func run(_ frames: Int) { for _ in 0..<frames where isRunning { onFrame(1.0 / 120) } }
}

/// The bars, caught and turned round in the middle of a move.
@MainActor
final class ChromeCollapseMoveTests: XCTestCase {
    private let ticker = HandTicker()
    private lazy var bars = ChromeCollapse(ticker: ticker)

    private func foldHalfway() -> CGFloat {
        bars.settle(to: 1)
        ticker.run(12)
        XCTAssertGreaterThan(bars.progress, 0.2)
        XCTAssertLessThan(bars.progress, 0.9)
        return bars.progress
    }

    func testCaughtMidMoveTheyStayWhereTheyAre() {
        let onScreen = foldHalfway()
        bars.grab()
        XCTAssertEqual(bars.progress, onScreen)
        XCTAssertEqual(bars.destination, onScreen)
        XCTAssertFalse(ticker.isRunning)
        // The finger moves them on from there.
        bars.track(bars.progress + 0.05)
        XCTAssertEqual(bars.progress, onScreen + 0.05, accuracy: 0.0001)
    }

    func testATapTurnsThemRoundFromWhereTheyAre() {
        let onScreen = foldHalfway()
        bars.reset()
        XCTAssertEqual(bars.progress, onScreen)
        XCTAssertEqual(bars.destination, 0)
        ticker.run(200)
        XCTAssertEqual(bars.progress, 0)
        XCTAssertFalse(ticker.isRunning)
    }

    func testFoldedOnlyOnceTheyAre() {
        _ = foldHalfway()
        XCTAssertFalse(bars.isFolded)
        ticker.run(200)
        XCTAssertTrue(bars.isFolded)
        bars.reset()
        ticker.run(1)
        XCTAssertFalse(bars.isFolded)
    }

    func testThePillWaitsForTheFinger() {
        bars.track(1)
        bars.grab()
        bars.returnUnasked()
        XCTAssertEqual(bars.destination, 1, "the finger has the list")
        bars.release()
        XCTAssertEqual(bars.destination, 0)
        ticker.run(200)
        XCTAssertEqual(bars.progress, 0)
    }

    func testADragAfterThePillAskedDropsIt() {
        bars.track(1)
        bars.grab()
        bars.returnUnasked()
        bars.grab()
        bars.release()
        XCTAssertEqual(bars.destination, 1)
    }

    func testOpenShellStopsAMove() {
        _ = foldHalfway()
        bars.setKeepsOpen(true)
        XCTAssertEqual(bars.progress, 0)
        XCTAssertFalse(ticker.isRunning)
    }

    /// Known on the coast's next frame, so it leaves them to get there.
    func testAskedForInACoastTheyAreSettling() {
        bars.track(1)
        XCTAssertFalse(bars.isSettling)
        bars.reset()
        XCTAssertTrue(bars.isSettling)
        ticker.run(200)
        XCTAssertFalse(bars.isSettling)
        XCTAssertEqual(bars.progress, 0)
    }

    func testNeverPastTheEnds() {
        bars.track(1.4)
        XCTAssertEqual(bars.progress, 1)
        bars.settle(to: 0)
        while ticker.isRunning {
            ticker.run(1)
            XCTAssertTrue((0...1).contains(bars.progress))
        }
    }
}

/// The dock and the keyboard.
final class PageKeyboardTests: XCTestCase {
    private func up(_ height: CGFloat, onPage: Bool = true) -> PageKeyboard {
        var keyboard = PageKeyboard()
        keyboard.willShow(onPage: onPage, height: height)
        return keyboard
    }

    func testASheetsKeyboardLeavesThePageAlone() {
        XCTAssertEqual(up(336, onPage: false), PageKeyboard())
        XCTAssertEqual(up(336, onPage: false).rootBottom(dockHeight: 83), 83)
    }

    func testASheetsKeyboardOverThePagesOwn() {
        var keyboard = up(336)
        keyboard.willShow(onPage: false, height: 300)
        XCTAssertEqual(keyboard, up(336), "nothing moves behind the sheet")
        keyboard.willHide()
        XCTAssertFalse(keyboard.isUp)
    }

    func testTheDocksRoomStaysUnderTheKeyboard() {
        XCTAssertEqual(up(336).rootBottom(dockHeight: 83.4), 83)
        XCTAssertEqual(up(336).rootBottom(dockHeight: 140), 140, "with the mini player")
    }

    func testAKeyboardLowerThanTheDockTakesItsRoom() {
        XCTAssertEqual(up(55).rootBottom(dockHeight: 83), 0)
    }

    /// Leaving a chat as its message box takes focus: iOS announces a
    /// keyboard of no height and never says it closed.
    func testAKeyboardOfNoHeightIsClosed() {
        XCTAssertEqual(up(0), PageKeyboard())
        XCTAssertEqual(up(0).rootBottom(dockHeight: 83), 83)
        for onPage in [true, false] {
            var keyboard = up(336)
            keyboard.willShow(onPage: onPage, height: 0)
            XCTAssertEqual(keyboard, PageKeyboard())
        }
    }

    func testNoDockNoRoom() {
        XCTAssertEqual(PageKeyboard().rootBottom(dockHeight: 0), 0)
        XCTAssertEqual(up(336).rootBottom(dockHeight: 0), 0)
    }
}

/// One move per object: what the views themselves must keep to.
final class MotionBarsSourceTests: XCTestCase {
    func testBarsPillAndButtonShareTheSpring() throws {
        let manager = try MotionBarsSource.read("HavenApp/Views/Components/Pills/ReturnPillManager.swift")
        let pill = try MotionBarsSource.read("HavenApp/Views/Components/Pills/ReturnPill.swift")
        let row = try MotionBarsSource.read("HavenApp/Views/Music/FloatingButtonRow.swift")
        let bars = try MotionBarsSource.read("HavenApp/Views/Feed/ChromeCollapse.swift")
        for source in [manager, pill, row, bars] {
            XCTAssertFalse(source.contains("Motion.bannerIn"))
            XCTAssertFalse(source.contains("Motion.chrome"))
        }
        XCTAssertFalse(pill.contains(".animation("), "the manager's move is the pill's only one")
        XCTAssertEqual(manager.components(separatedBy: "withAnimation(Motion.tapOpen)").count - 1, 2, "in and out")
    }

    func testALeavingTopPillHasItsOwnExit() throws {
        let lane = try MotionBarsSource.read("HavenApp/Views/Components/Pills/PillLane.swift")
        XCTAssertTrue(lane.contains("? Motion.bannerIn : Motion.bannerOut, value: lane.visible.contains(id))"))
        XCTAssertTrue(lane.contains(".transition(.asymmetric(insertion: .identity, removal: Self.exit))"))
    }

    func testOneKeyboardListenerForDockAndButtons() throws {
        let shell = try MotionBarsSource.read("HavenApp-iOS/Shell/iPhoneTabView.swift")
        let row = try MotionBarsSource.read("HavenApp/Views/Music/FloatingButtonRow.swift")
        XCTAssertFalse(shell.contains("keyboardWill"))
        XCTAssertFalse(row.contains("keyboardWill"))
        XCTAssertTrue(row.contains("withAnimation(move.animation)"))
    }

    func testAFingerCatchesTheBars() throws {
        let scroll = try MotionBarsSource.read("HavenApp/Views/Feed/ScrollChromeModifier.swift")
        XCTAssertTrue(scroll.contains("if newPhase == .interacting { chrome.grab() } else if oldPhase == .interacting { chrome.release() }"))
    }

    func testACoastLeavesBarsSomeoneAskedFor() throws {
        let scroll = try MotionBarsSource.read("HavenApp/Views/Feed/ScrollChromeModifier.swift")
        let commits = try XCTUnwrap(scroll.range(of: "if tracker.phase == .decelerating, chrome.isSettling { tracker.committed = true }"))
        let follows = try XCTUnwrap(scroll.range(of: "chrome.track(min(chrome.progress"))
        XCTAssertLessThan(commits.lowerBound, follows.lowerBound)
    }

    /// A gone keyboard's room stayed under an iPad chat's message box. A chat
    /// can be in a sheet, so any keyboard counts, not only the page's.
    func testChatsLeaveNoRoomForAKeyboardThatIsGone() throws {
        let row = try MotionBarsSource.read("HavenApp/Views/Music/FloatingButtonRow.swift")
        XCTAssertTrue(row.contains("content.ignoresSafeArea(.keyboard, edges: keyboard.isUp ? [] : .bottom)"))
        XCTAssertTrue(row.contains("self?.anyKeyboard.moves(move, shows: shows)"))
        for chat in ["HavenApp/Views/DMThreadView.swift", "HavenApp/Views/Groups/GroupChatView.swift"] {
            XCTAssertTrue(try MotionBarsSource.read(chat).contains(".modifier(NoLeftoverKeyboardSpace())"), chat)
        }
    }

    func testFloatingButtonsStayPutForOtherKeyboards() throws {
        let row = try MotionBarsSource.read("HavenApp/Views/Music/FloatingButtonRow.swift")
        XCTAssertTrue(row.contains(".ignoresSafeArea(.keyboard, edges: row.keyboard.isUp ? [] : .bottom)"))
        let fold = try MotionBarsSource.read("HavenApp/Views/Feed/ChromeFold.swift")
        XCTAssertTrue(fold.contains("OffOtherKeyboards(isOn: holdsItsPlace && anchor == .bottomTrailing)"))
    }
}
