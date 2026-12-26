import XCTest
@testable import MediaLogic

/// A group relay's page: what it lists, and which services count as found.
/// The answers are the ones gang.nostrvault.app (Pyramid 1.5.1) and
/// pyramid.fiatjaf.com (1.5.0) gave on 2026-12-26.
final class RelayPageTests: XCTestCase {
    private let url = "wss://groups.example"
    private let relay = String(repeating: "c", count: 64), stranger = String(repeating: "d", count: 64)
    private let host = String(repeating: "a", count: 64)
    private typealias Rules = RelayServiceRules

    // MARK: Info page

    private func info(_ json: String) -> RelayPageInfo? { RelayPageInfo(document: Data(json.utf8)) }

    func testTheInfoPage() throws {
        let full = try XCTUnwrap(info("""
        {"name":" the pyramid ","description":"Clubs.","icon":"https://a.example/i.png","banner":"http://a.example/b.png",
         "pubkey":"\(stranger)","self":"\(relay)","supported_nips":[1,29,"50",63],"supported_grasps":["GRASP-01"],
         "software":"https://github.com/fiatjaf/pyramid"}
        """))
        XCTAssertEqual(full.name, "the pyramid")
        XCTAssertEqual(full.iconURL?.absoluteString, "https://a.example/i.png")
        XCTAssertNil(full.bannerURL, "https only")
        XCTAssertEqual(full.relayKey, relay)
        XCTAssertEqual(full.selfKey, relay)
        XCTAssertEqual(full.nips, [1, 29, 50, 63])
        XCTAssertTrue(full.hostsCode)
        XCTAssertTrue(full.isPyramid)
        let bare = try XCTUnwrap(info(#"{"pubkey":"\#(stranger)","supported_grasps":[]}"#))
        XCTAssertEqual(bare.relayKey, stranger)
        XCTAssertNil(bare.selfKey, "the owner's key isn't the relay's own")
        XCTAssertFalse(bare.hostsCode)
        XCTAssertFalse(bare.isPyramid)
        XCTAssertNil(info("<!doctype html>"))
    }

    // MARK: Checks

    private func answer(_ status: Int, _ body: String = "", _ headers: [String: String] = [:]) -> Rules.Answer {
        Rules.Answer(status: status, headers: headers, body: Data(body.utf8))
    }

    func testOnlyTheRightAnswerIsAYes() {
        let web = answer(200, "<!doctype html>")
        XCTAssertTrue(Rules.hostsVoice(answer(204)))
        XCTAssertFalse(Rules.hostsVoice(answer(404)))
        XCTAssertFalse(Rules.hostsVoice(web))
        XCTAssertTrue(Rules.storesFiles(answer(401, "", ["x-reason": "missing \"Authorization\" header"])))
        XCTAssertFalse(Rules.storesFiles(answer(401)), "any site can ask for a sign-in")
        XCTAssertFalse(Rules.storesFiles(answer(404)))
        XCTAssertTrue(Rules.answersSites(answer(400, "missing domain parameter\n")))
        XCTAssertFalse(Rules.answersSites(web))
        XCTAssertTrue(Rules.listsSites(answer(200, "<p>sites served at</p>")))
        XCTAssertFalse(Rules.listsSites(web))
        XCTAssertTrue(Rules.streams(answer(403, "no publisher\n")))
        XCTAssertFalse(Rules.streams(answer(403, "Forbidden")))
        XCTAssertFalse(Rules.streams(web))
        XCTAssertTrue(Rules.plays(answer(200, "#EXTM3U\n#EXT-X-VERSION:3")))
        XCTAssertFalse(Rules.plays(web))
        XCTAssertFalse(Rules.plays(answer(403, "no publisher")))
    }

    // MARK: Menu

    /// As pyramid.fiatjaf.com sends it, with one feed renamed.
    private let page = """
    <a href="/popular/">popular</a><nav class="x"><a href="/" class="y">invite tree</a>
    <a href="https://fevela.me/?r={url}"><span x-init="$el.href.split('/')">browse</span></a><div><button>services <svg></svg></button>
    <a href="/groups/" class="p-2 hover:x">groups</a><a href="/grasp/">grasp</a><a href="/paywall/">paywall</a>
    <a href=/linkpreview/>linkpreview</a><a href="/wot/">wot</a></div>
    <a href="/local/" class="b">local <span class="c">&nbsp;(internal)</span></a><a href="/inbox/">inbox </a>
    <a href="/lux/">lux (popular)</a><a href="/bookmarks/">bookmarks </a><a href="/stats">stats</a>
    </nav><a href="/inbox2/">inbox</a>
    """

    func testTheMenu() {
        let menu = Rules.menu(page: page)
        XCTAssertEqual(menu.map(\.path), ["/groups", "/grasp", "/paywall", "/linkpreview", "/wot", "/local", "/inbox", "/lux", "/bookmarks", "/stats"])
        XCTAssertEqual(menu.first { $0.path == "/local" }?.text, "local (internal)")
        XCTAssertEqual(menu.first { $0.path == "/linkpreview" }?.text, "linkpreview")
        XCTAssertEqual(Rules.menu(page: "<html>nothing</html>"), [])
        XCTAssertEqual(Rules.feedCandidates(menu: menu).map(\.path), ["/inbox", "/lux", "/bookmarks", "/local", "/personal"])
        XCTAssertEqual(Rules.feedCandidates(menu: menu).map(\.kind), [.inbox, .popular, .bookmarks, .internal, .personal])
        XCTAssertEqual(Rules.feedCandidates(menu: []).map(\.path), ["/internal", "/personal"], "usually left out of the menu")
    }

    func testWhatTheRelaySaysItself() {
        var relay = RelayPageInfo()
        relay.nips = [29, 50, 63]
        relay.hostsCode = true
        XCTAssertEqual(Rules.listed(info: relay, menu: Rules.menu(page: page)), [.code, .search, .paidPosts, .linkPreviews])
        XCTAssertEqual(Rules.listed(info: relay, menu: []), [.code, .search])
        XCTAssertEqual(Rules.listed(info: RelayPageInfo(), menu: []), [])
    }

    // MARK: Special feeds

    func testAFeedIsOnOnlyWithTheRelaysOwnKey() {
        var main = RelayPageInfo(), its = RelayPageInfo()
        main.selfKey = relay
        its.name = "popular"
        let feed = RelayFeed(kind: .popular, path: "/lux")
        XCTAssertNil(Rules.confirmed(feed, info: its, relay: main), "switched off: 200, but no self")
        XCTAssertNil(Rules.confirmed(feed, info: nil, relay: main))
        its.selfKey = stranger
        XCTAssertNil(Rules.confirmed(feed, info: its, relay: main))
        XCTAssertNil(Rules.confirmed(feed, info: RelayPageInfo(), relay: RelayPageInfo()), "neither names a key")
        its.selfKey = relay
        XCTAssertEqual(Rules.confirmed(feed, info: its, relay: main)?.title, "Popular")
        its.name = "Lux"
        XCTAssertEqual(Rules.confirmed(feed, info: its, relay: main)?.title, "Popular", "its path, not a name")
        its.name = "Lux Picks"
        XCTAssertEqual(Rules.confirmed(feed, info: its, relay: main)?.title, "Lux Picks")
    }

    func testWhoMayRead() {
        XCTAssertEqual(Rules.readers(nil), .anyone)
        XCTAssertEqual(Rules.readers("auth-required: members only"), .members)
        XCTAssertEqual(Rules.readers("restricted: no"), .members)
        XCTAssertNil(Rules.readers("error: try later"))
        XCTAssertEqual(RelayFeed(kind: .bookmarks, path: "/bookmarks").address(on: url), "wss://groups.example/bookmarks/all")
        XCTAssertEqual(RelayFeed(kind: .popular, path: "/lux").address(on: url), "wss://groups.example/lux")
    }

    // MARK: Live

    private func stream(_ d: String, status: String = "live", at: Int64 = 10, by: String? = nil, address: String? = nil) -> LiveStream {
        LiveStream(id: d, pubkey: by ?? host, createdAt: at,
                   tags: [["d", d], ["status", status], ["streaming", address ?? "https://groups.example/stream/live/\(host).m3u8"]])!
    }

    func testOnlyTheStreamersOwnEventCounts() {
        func live(_ s: [LiveStream], blocked: Set<String> = []) -> [String] {
            Rules.liveCandidates(s, relayURL: url, blocked: blocked).map(\.identifier)
        }
        XCTAssertEqual(live([stream("a"), stream("b", at: 20)]), ["b", "a"])
        XCTAssertEqual(live([stream("a"), stream("a", status: "ended", at: 20)]), [], "the newest one ended it")
        XCTAssertEqual(live([stream("a", by: stranger)]), [], "someone else's stream")
        XCTAssertEqual(live([stream("a", address: "https://other.example/stream/live/\(host).m3u8")]), [])
        XCTAssertEqual(live([stream("a", address: "https://groups.example/stream/live/\(host).m3u8?x=1")]), [])
        XCTAssertEqual(live([stream("a")], blocked: [host]), [])
        XCTAssertEqual(Rules.liveCandidates([stream("a")], relayURL: url + "/path", blocked: []).count, 0)
    }

    // MARK: Groups

    private func event(_ kind: Int, _ tags: [[String]], at: Int = 1, by: String? = nil) -> GroupWireEvent {
        GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: by ?? relay, createdAt: at, kind: kind, tags: tags, content: "")
    }

    func testTheRelaysGroups() {
        var book = RelayGroupBook(relayURL: url)
        let key = GroupRouting.RelayKey.known(relay)
        func add(_ e: GroupWireEvent) { book.add(e, relayKey: key) }
        add(event(39000, [["d", "b"], ["name", "Birds"]]))
        add(event(39000, [["d", "c"], ["name", "Closed"], ["closed"]]))
        add(event(39000, [["d", "a"], ["name", "Apples"], ["livekit"]]))
        add(event(39000, [["d", "x"], ["name", "[deleted]"], ["private"], ["hidden"], ["closed"]]))
        add(event(39000, [["d", "f"], ["name", "Fake"]], by: stranger))
        add(event(39002, [["d", "b"], ["p", host], ["p", stranger]]))
        add(event(39004, [["d", "a"], ["participant", host]]))
        XCTAssertEqual(book.groups(relayKey: key).map(\.info.name), ["Apples", "Birds", "Closed"])
        add(event(9, [["h", "b"]], at: 50, by: host))
        add(event(9, [["h", "b"]], at: 40, by: host))
        add(event(9, [["h", "c"]], at: 90, by: host))
        add(event(9, [["h", "nobody"]], at: 90, by: host))
        let groups = book.groups(relayKey: key)
        XCTAssertEqual(groups.map(\.info.name), ["Birds", "Apples", "Closed"], "the last active one first")
        XCTAssertEqual(groups.map(\.lastAt), [50, nil, nil], "invite only: never")
        XCTAssertEqual(groups.map(\.members), [2, nil, nil])
        XCTAssertEqual(groups.map(\.voice), [nil, [host], nil])
        add(event(39000, [["d", "b"], ["name", "Old"]], at: 0))
        add(event(39000, [["d", "a"], ["name", "Zebras"]], at: 5))
        XCTAssertEqual(book.groups(relayKey: key).map(\.info.name), ["Birds", "Closed", "Zebras"])
    }

    func testOnlyOpenGroupsAreAskedForTheirLastMessage() {
        var book = RelayGroupBook(relayURL: url)
        for i in 0..<12 { book.add(event(39000, [["d", "g\(i)"]]), relayKey: .known(relay)) }
        book.add(event(39000, [["d", "closed"], ["closed"]]), relayKey: .known(relay))
        book.add(event(39000, [["d", "private"], ["private"]]), relayKey: .known(relay))
        let asked = RelayGroupBook.lastFilters(book.groups(relayKey: .known(relay)))
        XCTAssertEqual(asked.map(\.count), [10, 2])
        XCTAssertEqual(asked.flatMap { $0 }.compactMap { $0["limit"] as? Int }, Array(repeating: 1, count: 12))
        XCTAssertFalse(asked.flatMap { $0 }.contains { ["closed", "private"].contains(($0["#h"] as? [String])?.first) })
        XCTAssertEqual(RelayGroupBook.lastFilters([]).count, 0)
    }

    func testYourGroupRelays() {
        func ref(_ host: String, _ id: String) -> GroupRef { GroupRef(relayURL: "wss://\(host)", groupId: id) }
        let list = GroupRelay.list([ref("b.example", "1"), ref("a.example", "1"), ref("b.example", "2")])
        XCTAssertEqual(list.map(\.host), ["b.example", "a.example"])
        XCTAssertEqual(list.map(\.line), ["You're in 2 of its groups", "You're in 1 of its groups"])
    }

    // MARK: Open

    func testOpenKeepsYourOwnPickForTheWayBack() {
        let first = RelayVisitedFeed.opening("wss://r/a", title: "A", account: "me", picked: ["wss://mine"], last: nil)
        XCTAssertEqual(first.before, ["wss://mine"])
        let second = RelayVisitedFeed.opening("wss://r/b", title: "B", account: "me", picked: ["wss://r/a"], last: first)
        XCTAssertEqual(second.before, ["wss://mine"], "from feed to feed")
        let again = RelayVisitedFeed.opening("wss://r/b", title: "B", account: "me", picked: ["wss://r/b"], last: second)
        XCTAssertEqual(again.before, ["wss://mine"])
        let picked = RelayVisitedFeed.opening("wss://r/a", title: "A", account: "me", picked: ["wss://new"], last: second)
        XCTAssertEqual(picked.before, ["wss://new"], "picked by hand since")
        let other = RelayVisitedFeed.opening("wss://r/a", title: "A", account: "you", picked: ["wss://r/b"], last: second)
        XCTAssertEqual(other.before, ["wss://r/b"], "another account's visit is not yours")
        XCTAssertFalse(second.isOn(account: "me", picked: ["wss://r/b", "wss://x"]))
    }
}
