import XCTest

/// The list pages say what really happened, and offer a way on. The services
/// need the app's sockets, so these read the source.
final class ListPagesTruthTests: XCTestCase {

    func testBookmarksTellAFailedReadFromNone() throws {
        let service = try source("Services/BookmarkService.swift")
        XCTAssertTrue(service.contains("unanswered = lookup.event == nil && lookup.answered == 0"))
        XCTAssertTrue(service.contains("privateUnreadable = entries == nil"))
        let page = try source("Views/Bookmarks/BookmarksView.swift")
        let failed = try XCTUnwrap(page.range(of: "else if bookmarks.loadFailed {"))
        let none = try XCTUnwrap(page.range(of: "No bookmarks yet."))
        XCTAssertLessThan(failed.lowerBound, none.lowerBound)
        XCTAssertTrue(page.contains("&& !bookmarks.privateUnreadable {"))
        XCTAssertTrue(page.contains("if bookmarks.privateUnreadable && !loading {"))
    }

    func testAFailedCheckBeforeARestoreCanBeRetried() throws {
        let page = try source("Views/ListBackup/ListRestoreView.swift")
        let button = try XCTUnwrap(page.range(of: "Button(\"Try Again\") {"))
        let tap = page[button.upperBound...].prefix(200)
        XCTAssertTrue(tap.contains("problem = nil"))
        XCTAssertTrue(tap.contains("preview = nil"))
        XCTAssertTrue(tap.contains("await load()"))
    }

    func testARestoredBlockListReachesTheBlockedPage() throws {
        let service = try source("Services/ListBackupService.swift")
        let restore = try XCTUnwrap(service.range(of: "func restore(_ old: ListVersion"))
        let rest = service[restore.upperBound...]
        // Deferred, so it runs after the versions are read again.
        let apply = try XCTUnwrap(rest.range(of: "applyOwnMuteList(restored)"))
        let reload = try XCTUnwrap(rest.range(of: "await load()"))
        XCTAssertTrue(rest[..<apply.lowerBound].contains("defer {"))
        XCTAssertLessThan(apply.lowerBound, reload.lowerBound)
    }

    func testASecondUndeleteSendsTheSamePost() throws {
        let src = try source("Services/Nostr/NostrService+DeletedPosts.swift")
        let reuse = try XCTUnwrap(src.range(of: "if let sent = Self.undeletesSent[post.id] {"))
        let sign = try XCTUnwrap(src.range(of: "mineAndSignEventAsync("))
        let accepted = try XCTUnwrap(src.range(of: "guard outcome == .accepted else { return false }"))
        let clear = try XCTUnwrap(src.range(of: "Self.undeletesSent[post.id] = nil"))
        XCTAssertLessThan(reuse.lowerBound, sign.lowerBound)
        XCTAssertLessThan(accepted.lowerBound, clear.lowerBound)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
