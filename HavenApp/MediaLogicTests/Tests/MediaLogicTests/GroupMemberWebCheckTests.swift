import XCTest
@testable import MediaLogic

/// The join screen's member warning (Logen 2026-12-08): members outside your
/// web and people you blocked or muted, counted with WebGate before you join.
final class GroupMemberWebCheckTests: XCTestCase {
    private func key(_ c: String) -> String { String(repeating: c, count: 64) }
    private lazy var me = key("a")
    private lazy var friend = key("b")
    private lazy var stranger = key("c")
    private lazy var hop3 = key("d")
    private lazy var blocked = key("e")
    private lazy var mutedPerson = key("f")

    private var web: WebGate.Web {
        var web = WebGate.Web(own: [me], web: [friend], loose: [hop3], blocked: [blocked],
                              mutes: MuteList(privateTags: [["p", mutedPerson]]))
        // A distant connection ranked over the Discovery bar judges `.loose`
        // at any reach: a chat folds it, so the join screen counts it.
        web.rankedLoose = [hop3]
        return web
    }

    func testCountsOutsideAndBlockedSkippingMeAndFriends() {
        let c = GroupMemberWebCheck.counts(members: [me, friend, stranger, hop3, blocked, mutedPerson],
                                           in: web, me: me)
        XCTAssertEqual(c, .init(outside: 2, blocked: 2))
        XCTAssertEqual(GroupMemberWebCheck.line(c!),
                       "2 members are outside your web · 2 people you blocked or muted are here")
    }

    func testUppercaseAndDuplicateMembersCountOnce() {
        let c = GroupMemberWebCheck.counts(members: [stranger, stranger.uppercased(), me.uppercased()],
                                           in: web, me: me)
        XCTAssertEqual(c, .init(outside: 1, blocked: 0))
        XCTAssertEqual(GroupMemberWebCheck.line(c!), "1 member is outside your web")
    }

    func testSingleBlockedOnly() {
        let c = GroupMemberWebCheck.counts(members: [friend, blocked], in: web, me: me)!
        XCTAssertEqual(GroupMemberWebCheck.line(c), "1 person you blocked or muted is here")
    }

    func testAllInsideHasNoWarning() {
        let c = GroupMemberWebCheck.counts(members: [me, friend], in: web, me: me)!
        XCTAssertTrue(c.isClear)
        XCTAssertNil(GroupMemberWebCheck.line(c))
    }

    func testHiddenMemberListIsNilNotClear() {
        XCTAssertNil(GroupMemberWebCheck.counts(members: nil, in: web, me: me))
    }

    // MARK: - What shows (Tron #3262)

    private func show(signedIn: Bool = true, members: [String]?, loaded: Bool = true,
                      ready: Bool = true, blocks: Bool = true, web: WebGate.Web? = nil) -> GroupMemberWebCheck.Show {
        GroupMemberWebCheck.show(signedIn: signedIn, members: members, membersLoaded: loaded, ready: ready,
                                 blocksLoaded: blocks, in: web ?? self.web, me: me)
    }

    func testSignedOutShowsNothing() {
        XCTAssertEqual(show(signedIn: false, members: [stranger, blocked]), .nothing)
    }

    func testMembersNotAnsweredIsCheckingNotHidden() {
        XCTAssertEqual(show(members: nil, loaded: false), .checking)
        XCTAssertEqual(show(members: nil, loaded: true), .hidden)
    }

    /// Before the follows' lists are in the gate is fail-closed: the web is
    /// the follows alone, so a hop-2 member judges outside. No count then.
    func testNotReadyGateShowsCheckingNotACount() {
        let hop2 = key("9")
        let failClosed = WebGate.Web(own: [me], web: [friend])
        XCTAssertEqual(GroupMemberWebCheck.counts(members: [hop2], in: failClosed, me: me),
                       .init(outside: 1, blocked: 0))
        XCTAssertEqual(show(members: [friend, hop2], ready: false, web: failClosed), .checking)
    }

    func testMuteListNotSettledShowsChecking() {
        XCTAssertEqual(show(members: [friend, mutedPerson], blocks: false), .checking)
    }

    func testReadyShowsCountsOrNothing() {
        XCTAssertEqual(show(members: [friend, stranger, blocked]),
                       .counts("1 member is outside your web · 1 person you blocked or muted is here"))
        XCTAssertEqual(show(members: [me, friend]), .nothing)
    }

    func testWebReadyWaitsForTheSavedGraphOnlyWhenThereAreFollows() {
        XCTAssertFalse(GroupMemberWebCheck.webReady(followsKnown: false, follows: 0, savedGraph: 0))
        XCTAssertFalse(GroupMemberWebCheck.webReady(followsKnown: true, follows: 5, savedGraph: 0))
        XCTAssertTrue(GroupMemberWebCheck.webReady(followsKnown: true, follows: 5, savedGraph: 40))
        XCTAssertTrue(GroupMemberWebCheck.webReady(followsKnown: true, follows: 0, savedGraph: 0))
    }
}
