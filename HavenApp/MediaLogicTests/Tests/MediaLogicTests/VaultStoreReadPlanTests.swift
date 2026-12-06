import XCTest
@testable import MediaLogic

/// LogePhone froze on 2026-12-05: every notify / inbox / sync-round log line
/// re-read the whole Vault window (2,560 rows, 2 MB) and sorted every held
/// event on main, ~1,550 times in 27 h. VaultStoreReadPlan.
final class VaultStoreReadPlanTests: XCTestCase {
    private let key = VaultStoreReadPlan.key(owner: "ABC", generation: 3)
    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    func testFirstReadForAnAccountIsWhole() {
        let plan = VaultStoreReadPlan()
        XCTAssertEqual(plan.read(key: key, now: t0, newestHeld: 1_999_000, answered: true), .whole)
        XCTAssertEqual(plan.read(key: key, now: t0, newestHeld: 1_999_000, answered: false), .whole)
    }

    func testReadsWithinAMinuteOfAWholeOneAskOnlyWhatIsNew() {
        var plan = VaultStoreReadPlan()
        plan.wholeAnswered(key: key, at: t0)
        let soon = t0.addingTimeInterval(5)
        XCTAssertEqual(plan.read(key: key, now: soon, newestHeld: 1_999_900, answered: true),
                       .since(1_999_900 - VaultStoreReadPlan.slack))
        // A note dated ahead never pushes the since past now.
        XCTAssertEqual(plan.read(key: key, now: soon, newestHeld: 9_000_000, answered: true),
                       .since(2_000_005 - VaultStoreReadPlan.slack))
    }

    func testAWholeReadComesBackAfterTheFloorSoLateNotesShow() {
        var plan = VaultStoreReadPlan()
        plan.wholeAnswered(key: key, at: t0)
        let later = t0.addingTimeInterval(VaultStoreReadPlan.wholeFloor)
        XCTAssertEqual(plan.read(key: key, now: later, newestHeld: 1_999_900, answered: true), .whole)
    }

    func testASwitchResetOrEmptyListReadsWhole() {
        var plan = VaultStoreReadPlan()
        plan.wholeAnswered(key: key, at: t0)
        let soon = t0.addingTimeInterval(1)
        XCTAssertEqual(plan.read(key: VaultStoreReadPlan.key(owner: "abc", generation: 4), now: soon,
                                 newestHeld: 1_999_900, answered: true), .whole)
        XCTAssertEqual(plan.read(key: VaultStoreReadPlan.key(owner: "def", generation: 3), now: soon,
                                 newestHeld: 1_999_900, answered: true), .whole)
        XCTAssertEqual(plan.read(key: key, now: soon, newestHeld: nil, answered: true), .whole)
        plan.forget()
        XCTAssertEqual(plan.read(key: key, now: soon, newestHeld: 1_999_900, answered: true), .whole)
    }

    /// The 12-05 morning: a trigger every few seconds for an hour. Whole
    /// reads drop from one per trigger to one per minute.
    func testAnHourOfTriggersEveryFourSecondsReadsWholeOncePerMinute() {
        var plan = VaultStoreReadPlan()
        var whole = 0
        for second in stride(from: 0, to: 3_600, by: 4) {
            let now = t0.addingTimeInterval(TimeInterval(second))
            if plan.read(key: key, now: now, newestHeld: 1_999_000, answered: true) == .whole {
                whole += 1
                plan.wholeAnswered(key: key, at: now)
            }
        }
        XCTAssertEqual(whole, 60)
    }

    func testNotifiedIdsComeFromTheMarkers() {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "B", count: 64)
        let markers = [
            "type=reaction|kind=7|author=\(String(repeating: "c", count: 64))|id=\(a)|recipient=x",
            "type=zap|kind=9735|id=\(b)",
            "type=giftwrap|kind=1059|id=\(a)",
            "type=reply|id=short",
        ]
        XCTAssertEqual(VaultStoreReadPlan.notifiedIds(markers), [a, b.lowercased()])
    }

    func testSinceAndIdFiltersKeepEachStreamsScope() {
        let filters: [[String: Any]] = [
            ["kinds": [1], "authors": ["me"], "limit": 400],
            ["kinds": [7], "#p": ["me"], "limit": 500, "since": 2_000_100],
        ]
        let since = VaultStoreReadPlan.sinceFilters(filters, since: 2_000_000)
        XCTAssertEqual(since.map { $0["since"] as? Int64 }, [2_000_000, 2_000_100])
        XCTAssertEqual(since[0]["authors"] as? [String], ["me"])

        let ids = (0..<150).map { String(format: "%064x", $0) }
        let byId = VaultStoreReadPlan.idFilters(since, ids: ids)
        XCTAssertEqual(byId.count, 2)
        XCTAssertNil(byId[1]["since"])
        XCTAssertEqual((byId[0]["ids"] as? [String])?.count, VaultStoreReadPlan.maxIds)
        XCTAssertEqual(byId[0]["limit"] as? Int, VaultStoreReadPlan.maxIds)
        XCTAssertEqual(byId[1]["#p"] as? [String], ["me"])
        XCTAssertTrue(VaultStoreReadPlan.idFilters(filters, ids: []).isEmpty)
    }

    // MARK: - Wiring

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HavenApp/\(path)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The log triggers go through the gathered, foreground-only read, not
    /// straight to a whole read.
    func testLogTriggersWaitAndSkipTheBackground() throws {
        let capture = try source("Services/Relay/RelayProcessManager+OutputCapture.swift")
        let trigger = try XCTUnwrap(capture.range(of: "if !batch.notifyMarkers.isEmpty || !batch.inboxActivityKinds.isEmpty"))
        let rest = capture[trigger.lowerBound...].prefix(400)
        XCTAssertTrue(rest.contains("readVaultAfterChange(notifiedIds: VaultStoreReadPlan.notifiedIds(batch.notifyMarkers))"))
        XCTAssertFalse(rest.contains("readVaultFromStore()"))

        let direct = try source("Services/Nostr/NostrService+VaultDirectRead.swift")
        XCTAssertTrue(direct.contains("UIApplication.shared.applicationState == .background"))
        XCTAssertTrue(direct.contains("VaultStoreReadPlan.settle * 1_000_000_000"))
        XCTAssertTrue(direct.contains("followUp.plan.read(key: readKey"))
    }

    /// No sort of every held event on main and no redraw after each store
    /// read: flushEventBuffer sorts and redraws only when rows were added.
    func testAStoreReadNeverSortsTheWholeListOnMain() throws {
        let direct = try source("Services/Nostr/NostrService+VaultDirectRead.swift")
        let take = try XCTUnwrap(direct.range(of: "private func takeStoreRows("))
        let body = direct[take.lowerBound...].prefix(1_200)
        XCTAssertTrue(body.contains("self.flushEventBuffer()"))
        XCTAssertFalse(body.contains("events.sort"))
        XCTAssertFalse(body.contains("eventUpdateSubject.send()"))
    }
}
