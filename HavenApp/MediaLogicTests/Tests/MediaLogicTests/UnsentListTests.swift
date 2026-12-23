import XCTest
@testable import MediaLogic

/// A list no relay took yet, and when it may be sent again
/// (RESEARCH/NV_REFUSED_FOLLOW_LISTS_APPLE_WEB_2026_12_23.md).
final class UnsentListTests: XCTestCase {

    private func list(_ id: String, _ people: [String], at date: Int64) -> NostrEvent {
        NostrEvent(id: id, pubkey: "me", created_at: date, kind: 3, tags: people.map { ["p", $0] }, content: "", sig: "")
    }

    func testANewerListFromAnotherDeviceReplacesIt() {
        let base = list("base", ["ann"], at: 100)
        let unsent = UnsentList(list("mine", ["ann", "bob"], at: 200), on: base)
        XCTAssertFalse(unsent.isReplaced(by: nil))
        XCTAssertFalse(unsent.isReplaced(by: base), "the list it was built on")
        XCTAssertFalse(unsent.isReplaced(by: list("older", [], at: 50)))
        XCTAssertFalse(unsent.isReplaced(by: unsent.event), "itself")
        XCTAssertTrue(unsent.isReplaced(by: list("theirs", ["zoe"], at: 300)))
        XCTAssertTrue(unsent.isReplaced(by: list("theirs", ["zoe"], at: 150)), "this device's clock was ahead")
        XCTAssertTrue(UnsentList(list("mine", ["ann"], at: 200), on: nil).isReplaced(by: list("theirs", [], at: 100)))
    }

    func testItIsSentOnlyWhenEnoughRelaysAnswered() {
        let base = list("base", ["ann"], at: 100)
        let unsent = UnsentList(list("mine", ["ann", "bob"], at: 200), on: base)
        XCTAssertEqual(unsent.check(newest: base, base: .list(unsent.event)), .send)
        XCTAssertEqual(unsent.check(newest: nil, base: .unknown), .wait)
        XCTAssertEqual(unsent.check(newest: nil, base: .noRelayList), .wait)
        XCTAssertEqual(unsent.check(newest: list("theirs", [], at: 300), base: .unknown), .replaced, "one relay is enough to stop")
    }

    // MARK: - Where the app uses it

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent("HavenApp/" + path), encoding: .utf8)
    }

    /// Restore, merge and nuclear wait for a relay's yes, and offer Send again.
    func testRestoreMergeAndNuclearWaitForARelay() throws {
        for file in ["NostrService+ListRestore", "NostrService+ListMerge"] {
            let text = try source("Services/Nostr/\(file).swift")
            XCTAssertFalse(text.contains("postEvent(signed)"), "\(file) sends without waiting")
            XCTAssertTrue(text.contains("return await sendNewVersion(signed, on: current)"), file)
        }
        XCTAssertTrue(try source("Services/NuclearUnfollowService.swift").contains("case .notSent("))
        for view in ["ListBackup/ListRestoreView", "ListBackup/ListMergeView", "NuclearUnfollow/NuclearUnfollowListView"] {
            XCTAssertTrue(try source("Views/\(view).swift").contains("UnsentListRow(list:"), view)
        }
    }
}
