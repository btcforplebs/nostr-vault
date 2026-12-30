import XCTest
@testable import MediaLogic

/// A new post from the Groups feed goes to the relay on screen or nowhere,
/// never to the usual relays. The ways in: `NewPostTests`.
final class GroupsFeedPostTests: XCTestCase {
    private let a = "wss://a.example.com"

    func testAPostGoesOnlyToTheRelayOnScreen() {
        let post = GroupsFeedPost.from(relay: a, isKnown: true) { _ in false }
        XCTAssertEqual(post, .only(a))
        XCTAssertTrue(post.hasButton)
        XCTAssertNil(post.refusal)
    }

    func testARelayOnNeverConnectTakesNoPostAndSaysSo() {
        let post = GroupsFeedPost.from(relay: a, isKnown: true) { RelayBlocklist.isBlocked($0, in: ["wss://a.example.com/"]) }
        XCTAssertEqual(post, .neverConnect)
        XCTAssertFalse(post.hasButton)
        XCTAssertEqual(post.refusal?.title, "This relay is on Never Connect")
    }

    func testWithNoRelayThereIsNowhereToPost() {
        for (known, want) in [(true, GroupsFeedPost.noRelay), (false, .loading)] {
            let post = GroupsFeedPost.from(relay: nil, isKnown: known) { _ in false }
            XCTAssertEqual(post, want)
            XCTAssertFalse(post.hasButton)
            XCTAssertNotNil(post.refusal)
        }
    }
}
