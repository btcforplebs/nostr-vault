import XCTest
@testable import MediaLogic

/// A new post from the Relays feed goes to the picked relays or nowhere, and
/// every way to start one, there and in Groups, asks the same rule.
final class NewPostTests: XCTestCase {
    private let a = "wss://a.example.com", b = "wss://b.example.com", c = "wss://c.example.com"

    func testAPostGoesOnlyToThePickedRelays() {
        let post = RelaysFeedPost.from(picked: [a, b]) { _ in false }
        XCTAssertEqual(post, .only([a, b]))
        XCTAssertNil(post.refusal)
    }

    func testWithNothingPickedThePickerOpensInstead() {
        XCTAssertEqual(RelaysFeedPost.from(picked: []) { _ in false }, .pickFirst)
    }

    func testOnlyRelaysOnNeverConnectTakeNoPostAndSaySo() {
        let one = RelaysFeedPost.from(picked: [a]) { _ in true }
        XCTAssertEqual(one, .neverConnect(count: 1))
        XCTAssertEqual(one.refusal?.title, "This relay is on Never Connect")
        XCTAssertEqual(RelaysFeedPost.from(picked: [a, b]) { _ in true }.refusal?.title, "These relays are on Never Connect")
    }

    /// One of several blocked: the rest still take it, and the composer names it.
    func testTheComposerNamesTheRelayThatWontGetIt() {
        let isBlocked = { RelayBlocklist.isBlocked($0, in: [self.b]) }
        XCTAssertEqual(RelaysFeedPost.from(picked: [a, b], isBlocked: isBlocked), .only([a, b]))
        XCTAssertEqual(RelaysFeedPost.summary([a, b], expanded: false, isBlocked: isBlocked),
                       "Posting only to a.example.com. b.example.com is on Never Connect and won't get it.")
        XCTAssertEqual(RelaysFeedPost.summary([b], expanded: false, isBlocked: isBlocked),
                       "b.example.com is on Never Connect: this post can't be sent")
        XCTAssertEqual(RelaysFeedPost.summary([a, c, a], expanded: false, isBlocked: isBlocked),
                       "Posting only to a.example.com, c.example.com and 1 more")
        XCTAssertEqual(RelaysFeedPost.summary([], expanded: false, isBlocked: isBlocked), "No relays picked: this post can't be sent")
    }

    // MARK: The ways in

    /// Relays and Groups never reach the composer without relays.
    func testTheSharedRuleHasNoWayToTheUsualRelays() throws {
        let rule = try AppSource.part(of: "Views/Feed/NewPost.swift", from: "case .relays:", to: "default:")
        XCTAssertTrue(rule.contains("case .groups:"), rule)
        XCTAssertFalse(rule.contains("ComposeContext("), rule)
        XCTAssertEqual(rule.components(separatedBy: "return nil").count, 3, rule)
    }

    /// The button, the folded dock, ⌘N on an iPad and the widget all end here.
    func testTheFeedsPostAsksTheSharedRule() throws {
        let file = "Views/Feed/FeedView+FeedList.swift"
        let open = try AppSource.part(of: file, from: "private func openComposer() {", to: "\n    }\n")
        XCTAssertTrue(open.contains("composeContext = NewPost.context(from: feedService.feedMode)"), open)
        XCTAssertFalse(open.contains("ComposeContext("), open)
    }

    /// The hold menu's types would go to the usual relays: none in Relays or Groups.
    func testRelaysAndGroupsHaveNoHoldMenu() throws {
        XCTAssertTrue(try AppSource.read("Views/Feed/NewPost.swift")
            .contains("static func hasFan(in feed: FeedMode) -> Bool { feed != .relays && feed != .groups }"))
        let list = try AppSource.read("Views/Feed/FeedView+FeedList.swift")
        let button = try AppSource.part(of: "Views/Feed/FeedView+FeedList.swift", from: "if !NewPost.hasFan(in: feedService.feedMode) {", to: "PostFanButton(")
        XCTAssertTrue(button.contains("PlainPostButton(") && button.contains("} else {"), button)
        XCTAssertEqual(list.components(separatedBy: "PostFanButton(").count, 2)
        XCTAssertEqual(list.components(separatedBy: "openComposer(kind:").count, 3)
    }

    /// The rail, the side bar, the tab bar, ⌘N and the menu bar's New Note.
    func testEveryNewPostOnTheMacAsksTheSharedRule() throws {
        XCTAssertTrue(try AppSource.read("Views/MenuBar/MenuBarView+NewPost.swift")
            .contains("composing = NewPost.context(from: selectedTab == .feed ? FeedService.shared.feedMode : nil)"))
        XCTAssertTrue(try AppSource.read("Views/MenuBarView.swift")
            .contains("ComposeView(onDismiss: { composing = nil }, targetRelays: post.targetRelays)"))
        for file in ["Views/MenuBarView.swift", "Views/MenuBar/MenuBarView+MacShell.swift",
                     "Views/MenuBar/MenuBarView+TabBar.swift", "Views/MenuBar/MenuBarView+Sidebar.swift"] {
            let source = try AppSource.read(file)
            XCTAssertTrue(source.contains("newPost()"), file)
            XCTAssertFalse(source.contains("showingCompose") || source.contains("composing = ComposeContext"), file)
        }
    }

    /// Both feeds can say why there is no composer.
    func testBothFeedsShowTheRefusal() throws {
        for file in ["Views/RelaysFeed/RelaysFeedView.swift", "Views/GroupsFeed/GroupsFeedView.swift"] {
            XCTAssertTrue(try AppSource.read(file).contains(".modifier(NewPostRefusal())"), file)
        }
    }
}
