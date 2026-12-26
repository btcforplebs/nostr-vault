import XCTest
@testable import MediaLogic

/// A list no relay took yet, and when it may be sent again
/// (RESEARCH/NV_REFUSED_FOLLOW_LISTS_APPLE_WEB_2026_12_23.md).
final class UnsentListTests: XCTestCase {

    private func list(_ id: String, _ people: [String], at date: Int64) -> NostrEvent {
        NostrEvent(id: id, pubkey: "me", created_at: date, kind: 3, tags: people.map { ["p", $0] }, content: "", sig: "")
    }

    private func people(_ tags: [[String]]) -> [String] { tags.map { $0[1] } }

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

    /// The second refused change is built on the first, which no relay has.
    func testTwoRefusedInARowKeepTheRelaysDate() {
        let first = UnsentList(list("one", ["ann", "bob"], at: 200), on: list("base", ["ann"], at: 100))
        let second = UnsentList(list("two", ["ann", "bob", "cat"], at: 300), on: first.event, was: first)
        XCTAssertEqual(second.builtOn, 100)
        XCTAssertTrue(second.isReplaced(by: list("theirs", ["zoe"], at: 150)))
    }

    /// A relay gets the first one late, from the vault.
    func testAnEarlierOneArrivingLateIsNotAnotherDevices() throws {
        let first = UnsentList(list("one", ["ann", "bob"], at: 200), on: list("base", ["ann"], at: 100))
        let second = UnsentList(list("two", ["ann", "bob", "cat"], at: 300), on: first.event, was: first)
        let third = UnsentList(list("three", ["ann"], at: 400), on: second.event, was: second)
        let relaunched = try JSONDecoder().decode(UnsentList.self, from: JSONEncoder().encode(third))
        XCTAssertFalse(relaunched.isReplaced(by: first.event))
        XCTAssertFalse(relaunched.isReplaced(by: second.event))
    }

    func testItIsSentOnlyWhenEnoughRelaysAnswered() {
        let base = list("base", ["ann"], at: 100)
        let unsent = UnsentList(list("mine", ["ann", "bob"], at: 200), on: base)
        XCTAssertEqual(unsent.check(newest: base, base: .list(unsent.event)), .send)
        XCTAssertEqual(unsent.check(newest: nil, base: .unknown), .wait)
        XCTAssertEqual(unsent.check(newest: nil, base: .noRelayList), .wait)
        XCTAssertEqual(unsent.check(newest: list("theirs", [], at: 300), base: .unknown), .replaced, "one relay is enough to stop")
    }

    /// A tapped follow counts (Logen 2026-12-03): it goes on top of theirs.
    func testTapsGoOnTopOfANewerList() {
        let base = list("base", ["ann", "bob"], at: 100)
        let follow = UnsentList(list("one", ["ann", "bob", "dan"], at: 200), on: base, tap: true)
        let unfollow = UnsentList(list("two", ["ann", "dan"], at: 300), on: follow.event, was: follow, tap: true)
        let theirs = list("theirs", ["ann", "bob", "zoe"], at: 400)
        XCTAssertEqual(people(unfollow.puttingTaps(on: theirs, tags: theirs.tags)), ["ann", "zoe", "dan"])
        XCTAssertEqual(people(unfollow.puttingTaps(on: base, tags: base.tags)), ["ann", "bob"], "not replaced: nothing to move")
    }

    /// With a restore, merge or nuclear unfollow in it, before or after the
    /// tap, it is sent whole or not at all.
    func testARestoreInItIsNeverPutOnTop() {
        let base = list("base", ["ann"], at: 100), theirs = list("theirs", ["zoe"], at: 400)
        let restore = UnsentList(list("one", ["ann", "bob"], at: 200), on: base)
        let thenTap = UnsentList(list("two", ["ann", "bob", "dan"], at: 300), on: restore.event, was: restore, tap: true)
        XCTAssertNil(thenTap.tappedFrom)
        XCTAssertEqual(people(thenTap.puttingTaps(on: theirs, tags: theirs.tags)), ["zoe"])
        let tap = UnsentList(list("one", ["ann", "dan"], at: 200), on: base, tap: true)
        XCTAssertNil(UnsentList(list("two", ["bob"], at: 300), on: tap.event, was: tap).tappedFrom)
    }

    // MARK: - No answer isn't a no

    private func answers(_ asked: [String], _ said: [(String, Bool, String)]) -> RelayAnswers {
        var a = RelayAnswers()
        a.hear(.asked(asked))
        for (relay, success, message) in said { a.hear(.answer(relay: relay, success: success, message: message)) }
        return a
    }

    private func followSent(_ a: RelayAnswers...) -> UnsentList {
        var list = UnsentList(self.list("mine", ["ann", "dan"], at: 200), on: self.list("base", ["ann"], at: 100), tap: true)
        for answer in a {
            list.update("mine") { $0.send(overlapping: false) }
            XCTAssertTrue(list.inDoubt, "while it is sent")
            list.update("mine") { $0.refused(answer, stillSending: false) }
        }
        return list
    }

    func testWhichRelaysMayHaveIt() {
        let no = answers(["a", "b"], [("a", false, "blocked: no"), ("b", false, "connection failed")])
        XCTAssertEqual(no.mayHaveIt, [])
        XCTAssertEqual(no.saidNo, ["a"])
        XCTAssertEqual(no.neverReached, ["b"])
        XCTAssertEqual(answers(["a"], [("a", false, "timeout"), ("a", false, "blocked: no")]).mayHaveIt, ["a"], "one timeout in any try")
        XCTAssertEqual(answers(["a"], [("a", false, "blocked: no"), ("a", false, "timeout")]).mayHaveIt, ["a"])
        XCTAssertEqual(answers(["a", "b"], [("a", false, "blocked: no")]).mayHaveIt, ["b"], "never reported")
        XCTAssertEqual(answers(["a"], [("a", false, "duplicate: have it")]).mayHaveIt, ["a"])
        XCTAssertEqual(answers(["a"], [("a", true, "")]).mayHaveIt, ["a"], "a relay that doesn't decide took it")
    }

    func testTapsGoOnTopOnlyAfterAClearNo() {
        let theirs = list("theirs", ["ann", "zoe"], at: 300)
        let no = answers(["a", "b"], [("a", false, "blocked: no"), ("b", false, "blocked: no")])
        let away = answers(["a", "b"], [("a", false, "blocked: no"), ("b", false, "connection failed")])
        let silent = answers(["a", "b"], [("a", false, "blocked: no"), ("b", false, "timeout")])
        func result(_ a: RelayAnswers...) -> [String] {
            var l = followSent()
            for x in a { l.update("mine") { $0.send(overlapping: false) }; l.update("mine") { $0.refused(x, stillSending: false) } }
            return people(l.puttingTaps(on: theirs, tags: theirs.tags))
        }
        XCTAssertEqual(result(no), ["ann", "zoe", "dan"])
        XCTAssertEqual(result(away), ["ann", "zoe", "dan"])
        XCTAssertEqual(result(silent), ["ann", "zoe"])
        XCTAssertEqual(result(silent, away), ["ann", "zoe"], "the silent one wasn't asked again")
        XCTAssertEqual(result(silent, no), ["ann", "zoe", "dan"], "it said no since")
    }

    /// The app closed during a resend: every relay may have it until each said no.
    func testClosingTheAppDuringAResendIsNoAnswer() throws {
        let theirs = list("theirs", ["ann", "zoe"], at: 300)
        let away = answers(["a", "b"], [("a", false, "blocked: no"), ("b", false, "connection failed")])
        var open = followSent(away)
        XCTAssertFalse(open.inDoubt)
        open.update("mine") { $0.send(overlapping: false) }
        var relaunched = try JSONDecoder().decode(UnsentList.self, from: JSONEncoder().encode(open))
        XCTAssertEqual(people(relaunched.puttingTaps(on: theirs, tags: theirs.tags)), ["ann", "zoe"])
        relaunched.update("mine") { $0.send(overlapping: false) }
        relaunched.update("mine") { $0.refused(away, stillSending: false) }
        XCTAssertTrue(relaunched.inDoubt, "b wasn't reached since")
    }

    /// A list built on one in doubt has that change in it too.
    func testADoubtCarriesOverUntilARelayTakesTheEarlierOne() {
        let first = followSent(answers(["a"], [("a", false, "timeout")]))
        var second = UnsentList(list("two", ["ann", "dan", "eve"], at: 300), on: first.event, was: first, tap: true)
        XCTAssertTrue(second.inDoubt)
        XCTAssertTrue(second.carries("mine"))
        second.tookEarlier(first.event)
        XCTAssertFalse(second.inDoubt)
        XCTAssertEqual(second.builtOn, 200)
        let theirs = list("theirs", ["ann", "zoe"], at: 400)
        XCTAssertEqual(people(second.puttingTaps(on: theirs, tags: theirs.tags)), ["ann", "zoe", "eve"], "dan, undone there, stays undone")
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
        XCTAssertTrue(try source("Services/NuclearUnfollowService.swift").contains("switch UnsentFollowLists.shared.state(of: event"))
        for view in ["ListBackup/ListRestoreView", "ListBackup/ListMergeView", "NuclearUnfollow/NuclearUnfollowListView"] {
            XCTAssertTrue(try source("Views/\(view).swift").contains("UnsentListRow(list:"), view)
        }
    }
}
