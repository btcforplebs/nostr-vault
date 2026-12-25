import XCTest
@testable import MediaLogic

/// "Publish as me" (Logen 9f8514ac): the account itself is the show.
final class ShowPublishAsMeTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }

    func testAsMeSendsOnlyThe10154NeverTheOwnersProfileOrLists() {
        let owner = key("a")
        let show = PodcastEventBuilder.Show(title: "Me", owner: owner, guid: "g")
        let kinds = ShowPublishFlow.showTemplates(show, signer: .asMe, writeRelays: ["wss://r"],
                                                  servers: ["https://s"]).map(\.kind)
        XCTAssertEqual(kinds, [PodcastDiscoveryKind.nativeShow])
        for kept in [0, 10002, 10063] { XCTAssertFalse(kinds.contains(kept), "as me must not rewrite kind \(kept)") }
    }

    func testSeparateKeyStillSendsAllFour() {
        let show = PodcastEventBuilder.Show(title: "S", owner: key("a"), guid: "g")
        let kinds = ShowPublishFlow.showTemplates(show, signer: .ownKey, writeRelays: ["wss://r"],
                                                  servers: ["https://s"]).map(\.kind)
        XCTAssertEqual(kinds, [PodcastDiscoveryKind.nativeShow, 0, 10002, 10063])
    }

    func testAnEditLeavesTheShowsRelayAndServerListsAlone() throws {
        let show = PodcastEventBuilder.Show(title: "S", owner: key("a"), guid: "g")
        let all = ShowPublishFlow.showTemplates(show, signer: .ownKey, writeRelays: ["wss://r"], servers: ["https://s"])
        var original = PodcastShowOriginal(tags: [["title", "S"]], content: "")
        func kinds(_ missing: Set<Int>) -> [Int] { ShowPublishFlow.editTemplates(all, of: original, missing: missing).map(\.kind) }
        XCTAssertEqual(kinds([]), [PodcastDiscoveryKind.nativeShow, 0])
        XCTAssertEqual(kinds([10063]), [PodcastDiscoveryKind.nativeShow, 0, 10063], "one it never had")
        original.profileUnread = true
        XCTAssertEqual(kinds([]), [PodcastDiscoveryKind.nativeShow], "a profile may be out there unseen")
        // Only an edit of a show that is out: a new one sends all four.
        let publish = try AppSource.part(of: "Services/Podcast/PodcastPublisher.swift", from: "static func publishShow(", to: "\n    }\n")
        XCTAssertTrue(publish.contains("if let original = show.original, signer == .ownKey {"))
        // A show with no list of its own: `own` is then the main account's
        // relays, and sending there would link another account to it.
        XCTAssertTrue(publish.contains("if known.listed {"))
    }

    func testAsMeIsTheDefaultOnlyWhileTheSlotIsFree() {
        typealias Base = ListMerge.EditBase<Int>
        XCTAssertEqual(ShowPublishFlow.asMeSlot(Base.none, found: false), .free)
        XCTAssertEqual(ShowPublishFlow.asMeSlot(Base.list(1), found: true), .taken)
        XCTAssertEqual(ShowPublishFlow.asMeSlot(Base.unknown, found: true), .taken, "seen on one relay is enough to refuse")
        // Too few relays answered: can't know, so never risk replacing a show.
        XCTAssertEqual(ShowPublishFlow.asMeSlot(Base.unknown, found: false), .unknown)
        XCTAssertEqual(ShowPublishFlow.asMeSlot(Base.noRelayList, found: false), .unknown)
        XCTAssertEqual(ShowPublishFlow.defaultSigner(.free), .asMe)
        XCTAssertEqual(ShowPublishFlow.defaultSigner(.taken), .ownKey)
        XCTAssertEqual(ShowPublishFlow.defaultSigner(.unknown), .ownKey)
        XCTAssertNil(ShowPublishFlow.asMeBlocked(.free))
        XCTAssertNotNil(ShowPublishFlow.asMeBlocked(.taken))
        XCTAssertNotNil(ShowPublishFlow.asMeBlocked(.unknown))
    }

    func testAsMeIsTheOwnersOwnKeyOnly() {
        XCTAssertTrue(ShowPublishFlow.isAsMe(show: key("A"), owner: key("a")))
        XCTAssertFalse(ShowPublishFlow.isAsMe(show: key("b"), owner: key("a")))
        XCTAssertFalse(ShowPublishFlow.isAsMe(show: "", owner: ""))
    }

    func testOwnerListNamesItselfSoTheHostClaimVerifies() {
        let owner = key("a")
        let list = PodcastEventBuilder.ownerLists(shows: PodcastEventBuilder.adding(owner, to: [key("b")]))
        XCTAssertEqual(list.map(\.kind), PodcastDiscoveryKind.authoredPodcasts)
        var claims = PodcastHostClaims()
        claims.ingest(PodcastDiscoveryEvent(id: "1", pubkey: owner, createdAt: 1, kind: list[0].kind,
                                            tags: list[0].tags, content: ""))
        XCTAssertTrue(claims.verifies(host: owner, show: owner))
        XCTAssertTrue(claims.verifies(host: owner, show: key("b")), "existing shows stay listed")
        let tenOneFiftyFour = PodcastEventBuilder.show(PodcastEventBuilder.Show(title: "Me", owner: owner, guid: "g"))
        XCTAssertTrue(tenOneFiftyFour.tags.contains(["p", owner, "host"]))
    }
}
