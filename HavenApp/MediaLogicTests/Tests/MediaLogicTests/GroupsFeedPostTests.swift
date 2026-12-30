import XCTest
@testable import MediaLogic

/// A new post from the Groups feed goes to the relay on screen or nowhere,
/// never to the usual relays. The rule, and every way in that must use it.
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

    // MARK: The ways in

    /// The button, the folded dock, ⌘N on an iPad and the widget all end here.
    func testTheFeedsPostNeverFallsThroughToTheNormalComposer() throws {
        let file = "Views/Feed/FeedView+FeedList.swift"
        let open = try AppSource.part(of: file, from: "private func openComposer() {", to: "\n    }\n")
        XCTAssertTrue(open.contains("} else if feedService.feedMode == .groups {\n            composeContext = GroupsFeedPost.compose()\n"), open)
        // The post types would go to the usual relays: no fan in Groups.
        let button = try AppSource.part(of: file, from: "if feedService.feedMode == .groups {\n                        GroupsFeedPostButton", to: "PostFanButton(")
        XCTAssertTrue(button.contains("} else {"), button)
        XCTAssertEqual(try AppSource.read(file).components(separatedBy: "PostFanButton(").count, 2)
    }

    /// The rail, the side bar, the tab bar, ⌘N and the menu bar's New Note.
    func testEveryNewPostOnTheMacAsksTheSameRule() throws {
        let rule = try AppSource.read("Views/MenuBar/MenuBarView+NewPost.swift")
        XCTAssertTrue(rule.contains("if selectedTab == .feed, FeedService.shared.feedMode == .groups {\n            composing = GroupsFeedPost.compose()\n"))
        let window = try AppSource.read("Views/MenuBarView.swift")
        XCTAssertTrue(window.contains("ComposeView(onDismiss: { composing = nil }, targetRelays: post.targetRelays)"))
        for file in ["Views/MenuBarView.swift", "Views/MenuBar/MenuBarView+MacShell.swift",
                     "Views/MenuBar/MenuBarView+TabBar.swift", "Views/MenuBar/MenuBarView+Sidebar.swift"] {
            let source = try AppSource.read(file)
            XCTAssertTrue(source.contains("newPost()"), file)
            XCTAssertFalse(source.contains("showingCompose") || source.contains("composing = ComposeContext"), file)
        }
    }
}
