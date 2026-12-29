import XCTest
@testable import MediaLogic

/// Proof of work is for posts: a reaction or a private message is never mined, whatever an older version saved.
final class PowPostsOnlyTests: XCTestCase {
    private let retired = ["pow_reaction_enabled", "pow_reaction_difficulty", "pow_dm_enabled", "pow_dm_difficulty"]
    private let post = ["pow_note_enabled", "pow_note_difficulty"]

    override func tearDown() {
        (retired + post).forEach(UserDefaults.standard.removeObject(forKey:))
    }

    func testPostsKeepTheSavedSetting() {
        let d = UserDefaults.standard
        d.set(true, forKey: "pow_note_enabled")
        d.set(20, forKey: "pow_note_difficulty")
        XCTAssertTrue(PowPreferences.snapshot().noteEnabled)
        XCTAssertEqual(PowPreferences.snapshot().noteDifficulty, 20)
        d.set(false, forKey: "pow_note_enabled")
        XCTAssertFalse(PowPreferences.snapshot().noteEnabled)
    }

    func testPostsAreOnAt16BitsOnAFreshInstall() {
        post.forEach(UserDefaults.standard.removeObject(forKey:))
        XCTAssertTrue(PowPreferences.snapshot().noteEnabled)
        XCTAssertEqual(PowPreferences.snapshot().noteDifficulty, 16)
    }

    func testOldReactionAndMessageValuesAreDeletedAndThePostOnesStay() throws {
        let name = "PowPostsOnlyTests"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        (retired + post).forEach { d.set(24, forKey: $0) }
        PowPreferences.removeRetiredValues(from: d)
        retired.forEach { XCTAssertNil(d.object(forKey: $0), $0) }
        post.forEach { XCTAssertEqual(d.integer(forKey: $0), 24, $0) }
    }

    /// Every post still goes out through the miner with the post setting.
    func testPostsAreSentThroughTheMiner() throws {
        for path in ["Views/Compose/ComposeView+Posting.swift", "Services/PendingPostManager.swift",
                     "Services/Nostr/NostrService+DeletedPosts.swift", "Services/Audio/AudioCommentsLoader.swift"] {
            let code = try source(path)
            XCTAssertTrue(code.contains("mineAndSignEventAsync("), path)
            XCTAssertTrue(code.contains(".noteEnabled ? "), path)
        }
        XCTAssertTrue(try source("Services/MediaPostQueue.swift").contains("difficulty: post.powDifficulty"))
    }

    /// No file in the app mines a reaction, and the private message code never reaches the miner.
    func testReactionsAndMessagesNeverReachTheMiner() throws {
        let mined = try NSRegularExpression(pattern: #"mineAndSignEvent(Async)?\(\s*kind:\s*(4|7|13|14|15|17|1059)\b"#)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8)
            XCTAssertNil(mined.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)), file.lastPathComponent)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 500)
        for path in ["Services/NIP17Service.swift", "Views/FeedActions.swift", "Views/Articles/ArticleReaderView.swift"] {
            let code = try source(path)
            XCTAssertFalse(code.contains("ineAndSign"), path)
            XCTAssertFalse(code.contains("PowPreferences"), path)
        }
    }

    private let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("HavenApp")

    private func source(_ path: String) throws -> String {
        try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
