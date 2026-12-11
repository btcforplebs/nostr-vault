import XCTest
@testable import MediaLogic

/// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md):
/// the three lists, the health line, the fix that adds the recommended relays,
/// Start over, Save's rules and its words list by list, and the Vault's
/// `fipsmesh` carry-over through every new path (LEAN §0.3). Same cases as
/// web `test/relays-one-page.test.mjs` (#3508, with Tron's four fixes).
final class RelaysPageLogicTests: XCTestCase {
    typealias L = RelaysPageLogic
    private let primal = "wss://relay.primal.net", btc = "wss://relay.btcforplebs.com"
    private let mesh = ["fipsmesh", "fipsmesh://npub1meshvault/", "write"]

    private func key(_ u: String) -> String { RelayMatrix.key(u) }
    private func published(read: [String] = ["wss://a.example"], write: [String] = ["wss://a.example"], dms: [String] = ["wss://a.example"],
                           known: Bool = true, dmKnown: Bool = true, kept: [[String]] = []) -> RelayDraft.Published {
        RelayDraft.Published(read: read, write: write, dms: dms, relayListKnown: known, dmListKnown: dmKnown, kept: kept)
    }
    private func start(_ p: RelayDraft.Published) -> RelayDraft.State {
        RelayDraft.start(RelayMatrix.Lists(read: [], write: [], dms: [], search: ["wss://search.example"], importing: []), published: p)
    }

    // MARK: Lists

    func testEachListShowsItsRelaysAndARemovedOneStaysStruckUntilSave() {
        var s = start(published(read: ["wss://a.example", "wss://b.example"], write: ["wss://a.example"], dms: ["wss://b.example"]))
        XCTAssertEqual(L.entries(s, list: .posts).map(\.url), ["wss://a.example"])
        XCTAssertEqual(L.entries(s, list: .read).map(\.url), ["wss://a.example", "wss://b.example"], "a relay shows in each list it's in")
        XCTAssertEqual(L.entries(s, list: .messages).map(\.url), ["wss://b.example"])
        s = L.set(s, url: "wss://a.example", list: .read, on: false)
        XCTAssertEqual(L.entries(s, list: .read), [.init(url: "wss://a.example", removed: true), .init(url: "wss://b.example", removed: false)])
        XCTAssertEqual(L.entries(s, list: .posts), [.init(url: "wss://a.example", removed: false)], "taken out of that list only")
        s = L.set(s, url: "wss://a.example", list: .read, on: true)
        XCTAssertEqual(RelayDraft.changeCount(s), 0, "Undo puts it back")
        let gone = RelayDraft.remove(s, key: key("wss://a.example"))
        XCTAssertTrue(L.entries(gone, list: .posts).allSatisfy(\.removed), "Remove from all lists strikes it everywhere")
        XCTAssertEqual(L.entries(L.set(gone, url: "wss://a.example", list: .posts, on: true), list: .read).first?.removed, false,
                       "Undo on a row removed everywhere brings its jobs back")
    }

    func testAddInOneListGivesOnlyThatJob() {
        let s = L.set(start(published()), url: "wss://new.example", list: .read, on: true)
        XCTAssertEqual(RelayDraft.jobs(s.draft, key("wss://new.example")), [.read])
        XCTAssertTrue(s.yours.contains(key("wss://new.example")))
    }

    // MARK: Health

    func testHealthWorstFirst() {
        let p = published()
        XCTAssertEqual(L.health(online: false, published: p, ownRelay: "", ownInboxes: [], reach: []).kind, .offline)
        XCTAssertEqual(L.health(online: true, published: nil, ownRelay: "", ownInboxes: [], reach: []).kind, .checking)
        let noPosts = L.health(online: true, published: published(write: []), ownRelay: "", ownInboxes: [], reach: [])
        XCTAssertEqual(noPosts.kind, .noPosts); XCTAssertEqual(noPosts.fix, .posts)
        XCTAssertEqual(L.health(online: true, published: published(write: []), ownRelay: "wss://mac.example", ownInboxes: [], reach: [.online]).kind,
                       .fine, "the Mac's own public relay is always in the list")
        let noInbox = L.health(online: true, published: published(dms: []), ownRelay: "", ownInboxes: [], reach: [.online])
        XCTAssertEqual(noInbox.kind, .noInbox); XCTAssertEqual(noInbox.fix, .messages)
        XCTAssertEqual(L.health(online: true, published: published(dms: []), ownRelay: "", ownInboxes: ["wss://mac.example/inbox"], reach: [.online]).kind, .fine)
        XCTAssertEqual(L.health(online: true, published: p, ownRelay: "", ownInboxes: [], reach: [.down, .pending]).kind, .checking)
        let down = L.health(online: true, published: p, ownRelay: "", ownInboxes: [], reach: [.down, .down])
        XCTAssertEqual(down.kind, .noneAnswering); XCTAssertEqual(down.fix, .all); XCTAssertTrue(down.check)
        XCTAssertEqual(L.health(online: true, published: p, ownRelay: "", ownInboxes: [], reach: [.down, .online]).kind, .fine,
                       "one relay down is its row's business")
    }

    func testTron3508_2_AListThatCouldNotBeCheckedAsksToCheckAgainNotBroken() {
        for p in [published(write: [], dms: [], known: false), published(dms: [], dmKnown: false)] {
            let line = L.health(online: true, published: p, ownRelay: "", ownInboxes: [], reach: [])
            XCTAssertEqual(line.kind, .unchecked)
            XCTAssertNil(line.fix, "no fix button on a list nobody could read")
            XCTAssertTrue(line.check)
        }
        var setup = published(write: [], dms: [], known: false)
        setup.hasAccount = false
        XCTAssertNotEqual(L.health(online: true, published: setup, ownRelay: "", ownInboxes: [], reach: []).kind, .unchecked,
                          "setup has no list to check")
    }

    // MARK: Fix

    func testFixAddsTheMissingRecommendedRelaysNeverReplacing() {
        let s = start(published(read: ["wss://a.example", primal], write: ["wss://a.example"], dms: []))
        let dm = L.addRecommended(s, fix: .messages)
        XCTAssertEqual(dm.added, [primal, btc])
        XCTAssertEqual(Set(RelayDraft.yoursLists(dm.state).dms.map(key)), Set([primal, btc].map(key)))
        XCTAssertEqual(Set(RelayDraft.yoursLists(dm.state).write.map(key)), [key("wss://a.example")], "posts untouched")
        let posts = L.addRecommended(s, fix: .posts)
        XCTAssertEqual(Set(RelayDraft.yoursLists(posts.state).write.map(key)), Set(["wss://a.example", primal, btc].map(key)))
        XCTAssertTrue(RelayDraft.jobs(posts.state.draft, key(primal)).contains(.read), "primal keeps its read")
        let all = L.addRecommended(s, fix: .all)
        XCTAssertEqual(L.addRecommended(all.state, fix: .all).added, [], "nothing missing: nothing to add")
        XCTAssertEqual(L.Health.confirmTitle(["relay.primal.net", "relay.btcforplebs.com"]), "Add relay.primal.net and relay.btcforplebs.com?")
        XCTAssertEqual(L.Health.confirmBody(L.Fix.all.carries), "They'll carry your posts and messages. You can change this any time.")
    }

    func testTron3508_3_TheFixKeepsSavesRules() {
        // The draft has no relay for mentions: Save would refuse it, so the fix does too.
        var s = start(published(read: ["wss://a.example"], write: ["wss://a.example"], dms: []))
        s = L.set(s, url: "wss://a.example", list: .read, on: false)
        let next = L.addRecommended(s, fix: .messages).state
        let plan = RelayDraft.plan(next, ownRelays: [], ownInbox: "")
        XCTAssertEqual(L.fixProblem(next, plan: plan, ownRelay: "", ownInboxes: []), RelayMatrix.Problem.noRead.title)
        // An unknown list would only be kept on this device: the fix says so and publishes nothing.
        let unknown = L.addRecommended(start(published(dms: [], dmKnown: false)), fix: .messages).state
        XCTAssertEqual(L.fixProblem(unknown, plan: RelayDraft.plan(unknown, ownRelays: [], ownInbox: ""), ownRelay: "", ownInboxes: []),
                       L.Health.unchecked)
        let fine = L.addRecommended(start(published(dms: [])), fix: .messages).state
        XCTAssertNil(L.fixProblem(fine, plan: RelayDraft.plan(fine, ownRelays: [], ownInbox: ""), ownRelay: "", ownInboxes: []))
    }

    func testSaveRefusesNoPostsNoMentionsOrAnEmptiedInbox() {
        let s = start(published(dms: ["wss://a.example"]))
        XCTAssertEqual(L.saveProblem(L.set(s, url: "wss://a.example", list: .posts, on: false), ownRelay: "", ownInboxes: []),
                       RelayMatrix.Problem.noWrite.title)
        XCTAssertNil(L.saveProblem(L.set(s, url: "wss://a.example", list: .posts, on: false), ownRelay: "wss://mac.example", ownInboxes: []))
        XCTAssertEqual(L.saveProblem(L.set(s, url: "wss://a.example", list: .messages, on: false), ownRelay: "", ownInboxes: []),
                       RelayMatrix.Problem.noDMs.title)
        XCTAssertNil(L.saveProblem(start(published(dms: [])), ownRelay: "", ownInboxes: []), "an inbox that was never set isn't Save's to block")
    }

    // MARK: Start over

    func testTron3508_4_StartOverSaysSaveRemovesTheOthers() throws {
        let s = L.startOver(start(published(read: ["wss://mine.example"], write: ["wss://mine.example"], dms: ["wss://mine.example"])))
        let tags = try XCTUnwrap(RelayDraft.plan(s, ownRelays: [], ownInbox: "").relayListTags)
        XCTAssertEqual(Set(tags.map { key($0[1]) }), Set([primal, btc].map(key)), "Save drops the turned-off relay")
        XCTAssertTrue(L.Advanced.startOverConfirm.hasSuffix("Saving removes them from your list."))
    }

    // MARK: fipsmesh carry-over (LEAN §0.3)

    func testFipsmeshTagSurvivesEverySaveThePageMakes() throws {
        let p = published(read: ["wss://a.example"], write: ["wss://a.example"], dms: [], kept: [mesh])
        let paths: [(String, RelayDraft.State)] = [
            ("add in a list", L.set(start(p), url: "wss://b.example", list: .posts, on: true)),
            ("remove from a list", L.set(L.set(start(p), url: "wss://b.example", list: .read, on: true), url: "wss://a.example", list: .read, on: false)),
            ("health fix", L.addRecommended(start(p), fix: .posts).state),
            ("start over", L.startOver(start(p))),
        ]
        for (name, state) in paths {
            let tags = try XCTUnwrap(RelayDraft.plan(state, ownRelays: [], ownInbox: "").relayListTags, name)
            XCTAssertEqual(tags.filter { $0.first == "fipsmesh" }, [mesh], "\(name) dropped the mesh tag: \(tags)")
        }
    }

    // MARK: Save words, list by list (Tron #3508 1)

    func testARefusedSaveNamesEachListAndNeverHidesWhichOne() {
        XCTAssertNil(L.refusal(relayList: .ok, dmInbox: nil))
        let dm = L.refusal(relayList: .ok, dmInbox: .changed) ?? ""
        XCTAssertTrue(dm.hasPrefix("DM inbox not saved: it changed in another app"), dm)
        XCTAssertTrue(dm.contains("Your relay list was held back too, so nothing was changed."), dm)
        let both = L.refusal(relayList: .unknown, dmInbox: .changed) ?? ""
        XCTAssertTrue(both.contains("Relay list not saved: your relays didn't answer") && both.contains("DM inbox not saved:"), both)
        let p = published(dms: ["wss://a.example"])
        let s = L.set(L.set(start(p), url: "wss://b.example", list: .posts, on: true), url: "wss://b.example", list: .messages, on: true)
        let plan = RelayDraft.plan(s, ownRelays: [], ownInbox: "")
        let checks = L.checks(opened: p, fresh: published(dms: ["wss://c.example"]), plan: plan)
        XCTAssertEqual(checks.relayList, .ok)
        XCTAssertEqual(checks.dmInbox, .changed)
    }

    // MARK: Recommended

    func testRecommendedStartersThenFollowsThenFast() {
        let s = start(published(read: [primal], write: [primal], dms: [primal]))
        let picks = L.picks(s, follows: [.init(url: "wss://f1.example", follows: 9), .init(url: btc, follows: 5), .init(url: "wss://f2.example", follows: 4),
                                         .init(url: "wss://f3.example", follows: 3), .init(url: "wss://f4.example", follows: 2)],
                            fastest: [(url: "wss://f1.example", ms: 40), (url: "wss://fast.example", ms: 60), (url: "wss://fast2.example", ms: 70),
                                      (url: "wss://fast3.example", ms: 80)],
                            blocked: [])
        XCTAssertEqual(picks.map(\.url), [btc, "wss://f1.example", "wss://f2.example", "wss://f3.example", "wss://fast.example", "wss://fast2.example"])
        XCTAssertEqual(picks.map(\.target), [.all, .read, .read, .read, .fast, .fast])
        XCTAssertEqual(picks[1].sub, "9 people you follow post here")
        XCTAssertEqual(picks[4].sub, "Fast from here · 60 ms")
    }

    func testNoKindNumbersInTheWords() {
        let words = [L.Words.intro, L.Words.publishBody, L.Words.held, L.Advanced.blockedFooter, L.Advanced.deviceFooter]
            + L.List.allCases.flatMap { [$0.title, $0.footer, $0.nostr] }
        for w in words { XCTAssertNil(w.range(of: #"\b(10002|10050|10006|NIP-\d+)\b"#, options: .regularExpression), w) }
    }
}
