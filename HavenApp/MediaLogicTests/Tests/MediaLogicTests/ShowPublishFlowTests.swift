import XCTest
@testable import MediaLogic

/// The publish screens' rules (F4 P2-A).
final class ShowPublishFlowTests: XCTestCase {
    private func key(_ c: Character) -> String { String(repeating: c, count: 64) }

    func testANewShowWaitsForASafeCopyBeforePublishing() {
        XCTAssertEqual(ShowPublishFlow.afterCreate(isSafe: false), .keepCopy)
        XCTAssertEqual(ShowPublishFlow.afterCreate(isSafe: true), .publishing)
    }

    func testShowFields() {
        XCTAssertNotNil(ShowPublishFlow.showProblem(title: "  ", image: nil, website: nil))
        XCTAssertNotNil(ShowPublishFlow.showProblem(title: "X", image: "http://img/a.jpg", website: nil))
        XCTAssertNotNil(ShowPublishFlow.showProblem(title: "X", image: nil, website: "javascript:alert(1)"))
        XCTAssertNil(ShowPublishFlow.showProblem(title: "X", image: "https://img/a.jpg", website: "https://site"))
        XCTAssertNil(ShowPublishFlow.showProblem(title: "X", image: "", website: ""))
    }

    func testEpisodeWaitsForAPublicCopy() {
        XCTAssertEqual(ShowPublishFlow.episodeProblem(title: "", hasFile: true, uploaded: true), "Give the episode a title.")
        XCTAssertEqual(ShowPublishFlow.episodeProblem(title: "E", hasFile: false, uploaded: false), "Pick an audio file.")
        XCTAssertNotNil(ShowPublishFlow.episodeProblem(title: "E", hasFile: true, uploaded: false))
        XCTAssertNil(ShowPublishFlow.episodeProblem(title: "E", hasFile: true, uploaded: true))
    }

    func testRemoveTakesOnlyThatShowOffTheListAndSaysTheKeyStays() {
        XCTAssertEqual(ShowPublishFlow.removing(key("a").uppercased(), from: [key("a"), key("b")]), [key("b")])
        XCTAssertTrue(ShowPublishFlow.removeBody.contains("can't take a key back"))
        XCTAssertTrue(ShowPublishFlow.removeBody.contains("nothing is deleted"))
    }

    func testTheftLine() {
        XCTAssertNil(ShowPublishFlow.theftLine(count: 0, show: "X"))
        XCTAssertTrue(ShowPublishFlow.theftLine(count: 2, show: "X")?.contains("2 events") == true)
    }

    func testEditKeepsTheGuidReadBackFromTheShow() {
        let owner = key("1"), showKey = key("4")
        let draft = PodcastEventBuilder.Show(title: "S", owner: owner, guid: "kept-guid")
        let t = PodcastEventBuilder.show(draft)
        let e = PodcastDiscoveryEvent(id: "s", pubkey: showKey, createdAt: 1, kind: t.kind, tags: t.tags, content: t.content)
        let built = PodcastNostrShowBuilder.show(pubkey: showKey, events: [e])
        XCTAssertEqual(built.guid, "kept-guid")
        XCTAssertEqual(ShowPublishFlow.guid(existing: built.guid), "kept-guid")
        XCTAssertNotEqual(ShowPublishFlow.guid(existing: nil), "")
    }

    func testDraftRoundTripsAsJSON() throws {
        let d = PodcastEventBuilder.Show(title: "S", description: "D", image: "https://i", websites: ["https://w"],
                                         owner: key("1"), guid: "g", categories: ["music"])
        let back = try JSONDecoder().decode(PodcastEventBuilder.Show.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
    }
}
