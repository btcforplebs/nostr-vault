import XCTest
@testable import MediaLogic

/// The message views need the whole app and can't be built here, so this
/// reads their source: which reader each one uses, and that nothing on the
/// drawing path asks the network for anything.
final class MessageCardWiringTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testBothBubblesDrawCardsAndReadableText() throws {
        for path in ["HavenApp/Views/DM/MessageBubbleView.swift", "HavenApp/Views/Groups/GroupBubble.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("MessageLinks.split("), path)
            XCTAssertTrue(text.contains("MessageLinkItem("), path)
        }
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageLinkItem.swift").contains("MessageLinkCard("))
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageBubbleView.swift").contains("MessageLinks.attributed("))
    }

    func testRowsQuotesAndNotificationsUseTheReadableText() throws {
        for path in ["HavenApp/Views/DMInboxView.swift", "HavenApp/Views/Groups/GroupInboxSection.swift",
                     "HavenApp/Views/DM/DMSearchResultsList.swift",
                     "HavenApp/Services/LocalNotificationService.swift",
                     "HavenApp/Services/LocalNotificationService+Groups.swift",
                     "HavenApp-iOS/Shell/Space/MessagesPeekPanel.swift"] {
            XCTAssertTrue(try source(path).contains("MessagePreview."), path)
        }
        // Quotes and reply bars: the same line, by way of the shared preview.
        XCTAssertTrue(try source("HavenApp/Models/Groups/GroupReply.swift").contains("MessagePreview.text("))
        XCTAssertTrue(try source("HavenApp/Views/DM/DMReplyQuoteText.swift").contains("replyTo: p.replyTo"))
        // The feed's formatter looks up the names it doesn't know.
        XCTAssertFalse(try source("HavenApp/Services/LocalNotificationService+Groups.swift").contains("resolveMentionsPlainText"))
        XCTAssertFalse(try source("HavenApp/Services/LocalNotificationService.swift")
            .contains("resolveMentionsPlainText(DMFile.displayText"))
    }

    /// The card asks only through MessageLinkLoader, whose rules
    /// MessageLinkLoaderTests proves.
    func testTheCardHasNoOtherWayToTheNetwork() throws {
        for path in ["HavenApp/Views/DM/MessageLinkCard.swift", "HavenApp/Views/DM/MessageLinkCardFace.swift"] {
            let text = try source(path)
            for asks in ["fetchMissing", "fetchQuoted", "requestRelayLists", "rememberNevent", "rememberHints", "AvatarView",
                         "RetryableAsyncImage", "AsyncImage", "MusicArtwork", "URLSession", "QuotedNoteView", "LinkPreview"] {
                XCTAssertFalse(text.contains(asks), "\(path): \(asks)")
            }
        }
    }

    /// The words are the feed quote's own, a hidden card's tap does nothing,
    /// and a block or unblock reaches a card on screen.
    func testTheCardHidesWhatAFeedQuoteHides() throws {
        let quote = try source("HavenApp/Views/Components/QuotedNoteView.swift")
        XCTAssertTrue(quote.contains("\"" + MessageLinkHide.blocked + "\""))
        XCTAssertTrue(quote.contains("\"" + MessageLinkHide.muted + "\""))
        let card = try source("HavenApp/Views/DM/MessageLinkCard.swift")
        XCTAssertTrue(card.contains("mutes.hides($0.note)"))
        XCTAssertTrue(card.contains("private func tap() {\n        guard hidden == nil else { return }"))
        XCTAssertTrue(card.contains("BlockedAccountsUpdated"))
    }

    /// In a request every photo and video sits behind the tap-to-load box.
    func testRequestMediaWaitsForATap() throws {
        let bubble = try source("HavenApp/Views/DM/MessageBubbleView.swift")
        for tile in ["RetryableAsyncImage(", "LockedDMPhotoTile(", "DMVideoTile(", "LockedDMVideoTile("] {
            XCTAssertTrue(bubble.contains(tile), tile)
        }
        XCTAssertEqual(bubble.components(separatedBy: "RequestMediaGate(").count - 1, 2, "one for photos, one for videos")
        XCTAssertTrue(try source("HavenApp/Views/DM/MessageBubbleView+Equatable.swift").contains("lhs.mediaWaits == rhs.mediaWaits"))
        XCTAssertTrue(try source("HavenApp/Views/DMThreadView.swift").contains("mediaWaits: !dmService.isInboxConversation(counterpartyPubkey)"))
    }
}
