import XCTest

/// Lane A-X2: while the engine runs it does all the loading; the app's old
/// paths (outbox plan, per-relay profile cursors, relay-list sockets, author
/// inbox sockets) run only while it is down, and every one of them reads the
/// one switch, `EngineFallback.active`, so they can be cut together later.
final class EngineFallbackRuleTests: XCTestCase {
    private func src(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    private func body(of function: String, in text: String, length: Int = 600) throws -> String {
        let start = try XCTUnwrap(text.range(of: function), "\(function) not found")
        return String(text[start.upperBound...].prefix(length))
    }

    func testOnlyTheSwitchAsksWhetherTheEngineRuns() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let readers = try files.filter {
            try String(contentsOf: $0, encoding: .utf8).contains("EngineLoads.running")
        }.map(\.lastPathComponent)
        XCTAssertEqual(readers, ["EngineFallback.swift"])
    }

    /// Any Following-like, any account: a second account and Articles /
    /// Polls / Media on Following are the engine's too.
    func testTheEngineOwnsEveryFollowingLike() throws {
        let following = try src("Services/RelayLoading/EngineFollowing.swift")
        let owns = try body(of: "var engineOwnsFollowing: Bool {", in: following, length: 250)
        XCTAssertTrue(owns.contains("isFollowingLikeFeed"), owns)
        XCTAssertTrue(owns.contains("!EngineFallback.active"), owns)
        XCTAssertFalse(owns.contains("ownerHexPubkey"), "not the owner's only: \(owns)")
    }

    func testTheOutboxPlanIsTheFallback() throws {
        let relays = try src("Services/Feed/FeedService+Relays.swift")
        let plan = try body(of: "func refreshOutboxPlan() {", in: relays, length: 200)
        XCTAssertTrue(plan.contains("!engineOwnsFollowing else {"), plan)
    }

    func testProfileOlderPagesAskTheEngineFirst() throws {
        let paging = try src("Views/Profile/ProfileFeedLoader+Paging.swift")
        let older = try body(of: "func loadOlderProfileNotes(engine: Bool = true) {", in: paging, length: 80)
        XCTAssertTrue(older.contains("if engine, loadOlderFromEngine() { return }"), older)
        let engine = try src("Views/Profile/ProfileFeedLoader+EnginePaging.swift")
        let ask = try body(of: "func loadOlderFromEngine() -> Bool {", in: engine, length: 80)
        XCTAssertTrue(ask.contains("guard !EngineFallback.active else {"), ask)
        // A nil answer pages the relays, never the engine again in a loop.
        XCTAssertTrue(engine.contains("self.loadOlderProfileNotes(engine: false)"))
    }

    /// Other people's lists: the socket lookup is only for an engine that
    /// is down or failed. Own accounts keep it (Tron #3555 M1: the
    /// directory's copy drops .onion/.fips/IP relays, and adopting it would
    /// cut them out of the owner's config and the next Save).
    func testRelayListSocketsAreTheFallback() throws {
        let fill = try src("Services/RelayLoading/EngineRelayListsFill.swift")
        let lookup = try body(of: "func relayListsFor(", in: fill, length: 2200)
        XCTAssertTrue(lookup.contains("guard !EngineFallback.active else {"), lookup)
        XCTAssertTrue(lookup.contains("lowered.subtracting(own)"), "own accounts stay off the directory")
        XCTAssertFalse(fill.contains("applyRelayList("), "the directory never writes an own list")
    }

    /// Tron #3555 M2: the opening engine call moves every relay's cursor a
    /// full page down, so its strangers' notes must be shown, or the scroll
    /// (which carries on below them) never shows them.
    func testProfileOpeningShowsTheEnginePage() throws {
        let loading = try src("Views/Profile/ProfileFeedLoader+Loading.swift")
        let ask = try body(of: "private func askEngineForNotes() {", in: loading, length: 900)
        XCTAssertTrue(ask.contains("self.showEngineEvents(res.events)"), ask)
        let show = try XCTUnwrap(ask.range(of: "showEngineEvents"))
        let loadingGate = try XCTUnwrap(ask.range(of: "self.isLoadingNotes"))
        XCTAssertLessThan(show.lowerBound, loadingGate.lowerBound, "shown even once the opening load settled")
    }

    /// Tron #3555 S1: older pages keep their own scroll, so the newest page
    /// (until=now, every 2 min) can't reset it.
    func testOlderPagesKeepTheirOwnScroll() throws {
        let following = try src("Services/RelayLoading/EngineFollowing.swift")
        XCTAssertTrue(following.contains("enginePage(until: until, older: true)"))
        XCTAssertTrue(following.contains("let scroll = older ? engineOlderScroll : nil"))
        XCTAssertTrue(following.contains("until: until, scroll: scroll)"))
        // A new book per feed load, not one that outlives a reload.
        let name = try body(of: "var engineOlderScroll: String {", in: following, length: 160)
        XCTAssertTrue(name.contains("feedSubGeneration"), name)
    }
}
