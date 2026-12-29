import XCTest
@testable import MediaLogic

/// Private chats, groups and live chat: photos that are still loading, words
/// that didn't send, and what is read from the views' own source.
final class ChatLoadRulesTests: XCTestCase {
    func testWordsThatDidNotSendComeBackAheadOfNewerOnes() {
        XCTAssertEqual(UnsentWords.back("hello", typedSince: ""), "hello")
        XCTAssertEqual(UnsentWords.back("hello", typedSince: " and more "), "hello and more")
        XCTAssertEqual(UnsentWords.back("hello", typedSince: "hello"), "hello", "the keyboard put the same words back")
    }

    func testScrollingAwayIsNotAFailure() {
        XCTAssertTrue(CancellationError().isCancelledLoad)
        XCTAssertTrue((URLError(.cancelled) as Error).isCancelledLoad)
        XCTAssertFalse((URLError(.timedOut) as Error).isCancelledLoad)
        XCTAssertFalse((CocoaError(.fileNoSuchFile) as Error).isCancelledLoad)
    }

    func testSendWaitsForPhotosStillLoading() throws {
        let dm = try source("Views/DMThreadView.swift"), group = try source("Views/Groups/GroupChatView.swift")
        XCTAssertTrue(dm.contains("mayEverSend: !isBlocked && !isSending && !tray.isReading,"))
        // Return on a Mac sends without the button.
        XCTAssertTrue(dm.contains("!isSending, !tray.isReading else { return }"))
        XCTAssertTrue(group.contains("!sending && !tray.isReading && ("))
        for (text, name) in [(dm, "DM"), (group, "group")] {
            XCTAssertFalse(text.contains("Task { await attach"), "\(name): every read is counted")
        }
    }

    func testAChatTakesACopiedVideo() throws {
        for file in ["Views/DMThreadView.swift", "Views/Groups/GroupChatView.swift"] {
            let text = try source(file)
            XCTAssertTrue(text.contains("switch await DMAttachmentTray.pasted()"), file)
            XCTAssertFalse(text.contains("PlatformClipboard.getImageData()"), file)
        }
    }

    /// The same failure twice gives the same text, so the text can't be what ends "Sending…".
    func testTryAgainEndsWhenTheTryDoes() throws {
        let line = try source("Views/DM/DMSendStatusLine.swift")
        let retry = try XCTUnwrap(line.range(of: "await onRetry()"))
        XCTAssertTrue(line[retry.upperBound...].contains("retrying = false"))
    }

    func testAFailedLiveMessageKeepsNewerWordsAndSaysWhy() throws {
        let player = try source("Views/Live/LiveStreamPlayerView.swift")
        XCTAssertTrue(player.contains("draft = UnsentWords.back(text, typedSince: draft)"))
        XCTAssertTrue(player.contains(".alert(\"Message not sent\""))
        XCTAssertTrue(try source("Views/DM/LockedDMPhotoTile.swift").contains("catch where error.isCancelledLoad"))
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
