import XCTest

/// Private chats and groups page, follow and hold their place with the one
/// list. The views pull in the whole app, so this reads their source.
final class ChatPagingWiringTests: XCTestCase {
    func testBothChatsUseTheOneList() throws {
        for path in ["Views/DMThreadView.swift", "Views/Groups/GroupChatView.swift"] {
            let view = try AppSource.read(path)
            XCTAssertTrue(view.contains("ChatMessageList(items:"), path)
            XCTAssertTrue(view.contains("openAt: openAt"), path)
            XCTAssertFalse(view.contains("ScrollViewReader"), path)
            XCTAssertFalse(view.contains("scrollTo("), path)
        }
    }

    func testTheListScrollsDownOnlyWhenTheRuleSaysSo() throws {
        let list = try AppSource.read("Views/Chat/ChatMessageList.swift")
        XCTAssertTrue(list.contains("DMThreadFollow.shouldFollow("))
        // Ours counts even when a message with a later clock is below it.
        XCTAssertTrue(list.contains("|| !sending.isSubset(of: tracker.sending)"))
        // The newest message being deleted is not a new one of ours.
        XCTAssertTrue(list.contains("newestIsFromMe: newestIsFromMe && !wasDeleted"))
        XCTAssertTrue(list.contains(".modifier(OnFingerScroll { tracker.finger($0) })"))
    }

    /// An iPad turned on its side showed only the first message of a short group:
    /// the scroll to the end overshoots in a list shorter than the screen.
    func testAShortGroupFillsTheScreen() throws {
        XCTAssertTrue(try AppSource.read("Views/Groups/GroupChatView.swift").contains("shortSitsLow: true"))
        XCTAssertTrue(try AppSource.read("Views/Chat/ChatMessageList.swift")
            .contains(".frame(minHeight: shortSitsLow ? height : nil, alignment: .bottom)"))
    }

    func testSearchResultsOpenAtTheMessage() throws {
        XCTAssertTrue(try AppSource.read("Views/DM/DMSearchResultsList.swift").contains("openAt: hit.messageID"))
        XCTAssertTrue(try AppSource.read("Views/Groups/GroupSearchHits.swift").contains("openAt: hit.messageID"))
        XCTAssertEqual(try AppSource.read("Views/DMInboxView.swift").components(separatedBy: "openAt: DMSearchHits.openAt(").count - 1, 2)
    }

    /// Older messages are not news.
    func testAnOlderPageRaisesNoAlert() throws {
        let service = try AppSource.read("Services/Groups/GroupService.swift")
        XCTAssertTrue(service.contains("live: role == .content && state.loaded && isMember(ref)"))
        XCTAssertTrue(service.contains("if role == .older { return olderGaveUp(sub, ref: ref) }"))
    }
}
