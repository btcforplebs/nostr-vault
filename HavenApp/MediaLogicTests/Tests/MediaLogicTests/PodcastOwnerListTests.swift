import XCTest
@testable import MediaLogic

/// The account's list of shows (10064/10164): never another account's, and
/// never written over a copy this device didn't see.
final class PodcastOwnerListTests: XCTestCase {
    private let publisher = "Services/Podcast/PodcastPublisher.swift"

    // MARK: - The right account

    func testTheListIsOnlySignedAsItsOwner() throws {
        let write = try AppSource.part(of: publisher, from: "static func publishOwnerLists(", to: "\n    }\n")
        XCTAssertTrue(write.contains("owner: String"), "the caller names whose list it is")
        XCTAssertTrue(write.contains("signAsOwner("))
        XCTAssertFalse(write.contains("ModePostPublisher.publish("), "nothing signs as whoever is active")
        let sign = try AppSource.part(of: publisher, from: "private static func signAsOwner(", to: "\n    }\n")
        XCTAssertTrue(sign.contains("guard lock.hex.lowercased() == owner else { throw PublishError.show(.accountChanged) }"))
        let checked = try XCTUnwrap(sign.range(of: "PostingAccount.signedAsLocked(")), sent = try XCTUnwrap(sign.range(of: "send(event"))
        XCTAssertLessThan(checked.lowerBound, sent.lowerBound, "checked again once signed, before it goes out")
    }

    func testRemoveTakesTheAccountAtTheTap() throws {
        let remove = try AppSource.part(of: "Views/Podcasts/Publish/PodcastManageShowPage.swift", from: "private func remove()", to: "\n    }\n")
        let taken = try XCTUnwrap(remove.range(of: "let owner = owner")), task = try XCTUnwrap(remove.range(of: "Task {"))
        XCTAssertLessThan(taken.lowerBound, task.lowerBound)
    }

    // MARK: - "None" from one relay is not enough

    private let owner = String(repeating: "a", count: 64)
    private let show = String(repeating: "b", count: 64)
    private let own = ["wss://one", "wss://two", "wss://three"]

    private func base(_ event: PodcastDiscoveryEvent?, answeredBy: Set<String>, asked: Int = 4) -> ListMerge.EditBase<PodcastDiscoveryEvent> {
        ListMerge.editBase(ReplaceableLookup(event: event, asked: asked, answered: answeredBy.count, answeredBy: answeredBy),
                           held: nil, own: own, now: 1_000, createdAt: { $0.createdAt })
    }

    private func list(_ kind: Int, at: Int64) -> PodcastDiscoveryEvent {
        PodcastDiscoveryEvent(id: "\(kind)", pubkey: owner, createdAt: at, kind: kind, tags: [["p", show]], content: "")
    }

    func testOneRelaySayingNoneNeverMeansAnEmptyListOrAFreeSlot() {
        let one = base(nil, answeredBy: ["wss://one"])
        XCTAssertNil(ShowPublishFlow.ownerList([one, one], owner: owner), "the relay with the list may be down")
        XCTAssertEqual(ShowPublishFlow.asMeSlot(one, found: false), .unknown)
    }

    func testEveryRelaySayingNoneIsAnEmptyListAndAFreeSlot() {
        let all = base(nil, answeredBy: ["wss://one", "wss://two", "wss://three", "wss://index"])
        XCTAssertEqual(ShowPublishFlow.ownerList([all, all], owner: owner), .init(shows: [], newestAt: nil))
        XCTAssertEqual(ShowPublishFlow.asMeSlot(all, found: false), .free)
    }

    func testMostRelaysWithTheListIsEnoughAndItsDateIsKept() {
        let most: Set<String> = ["wss://one", "wss://two"]
        let read = ShowPublishFlow.ownerList([base(list(10064, at: 50), answeredBy: most), base(list(10164, at: 70), answeredBy: most)],
                                             owner: owner)
        XCTAssertEqual(read, .init(shows: [show], newestAt: 70))
    }

    func testBothKindsHaveToBeKnownBecauseBothAreWritten() {
        let most: Set<String> = ["wss://one", "wss://two"]
        XCTAssertNil(ShowPublishFlow.ownerList([base(list(10064, at: 50), answeredBy: most), base(nil, answeredBy: most)], owner: owner))
    }

    /// user.kindpag.es takes about 7.4 s to say "none", and "none" needs every
    /// relay: at the default 6 s a first show could never go out.
    func testItWaitsLongEnoughForTheSlowestNone() throws {
        let read = try AppSource.part(of: publisher, from: "private static func editBase(", to: "\n    }\n")
        XCTAssertTrue(read.contains("timeout: RelayIndexers.ownListTimeout"))
        XCTAssertGreaterThan(RelayIndexers.ownListTimeout, 7.4)
    }

    func testNoRelayListSaysSoInsteadOfTryAgain() throws {
        let lookup = ReplaceableLookup<PodcastDiscoveryEvent>(event: nil, asked: 2, answered: 2, answeredBy: ["wss://index", "wss://index2"])
        let none = ListMerge.editBase(lookup, held: nil, own: [], now: 1_000, createdAt: { $0.createdAt })
        XCTAssertTrue(ShowPublishFlow.lacksRelayList([none]))
        XCTAssertFalse(ShowPublishFlow.lacksRelayList([base(nil, answeredBy: ["wss://one"])]))
        let current = try AppSource.part(of: publisher, from: "static func currentOwnerList(", to: "\n    }\n")
        let first = try XCTUnwrap(current.range(of: "throw PublishError.noRelayList")), then = try XCTUnwrap(current.range(of: "throw PublishError.listUnread"))
        XCTAssertLessThan(first.lowerBound, then.lowerBound)
        XCTAssertTrue(try AppSource.read("Views/Podcasts/Publish/PodcastShowEditorView.swift")
            .contains("case .noRelayList?: return ListMerge.noRelayListMessage"))
    }

    func testThePublisherAsksTheSameWayAsOtherLists() throws {
        let read = try AppSource.part(of: publisher, from: "private static func editBase(", to: "\n    }\n")
        XCTAssertTrue(read.contains("ListMerge.editBase(lookup, held: nil, own: NostrService.ownListRelays(for: owner)"))
        XCTAssertFalse(try AppSource.read(publisher).contains("answered > 0"))
    }
}
