import XCTest
@testable import MediaLogic

/// A form posts as the account it was opened as, or not at all.
final class FormOpenedAsTests: XCTestCase {
    private let alice = PostingAccount.Lock(npub: "npub1alice", hex: "aa")

    func testTheRule() {
        XCTAssertTrue(PostingAccount.isStill(alice, active: "npub1alice", owner: "npub1owner"))
        XCTAssertFalse(PostingAccount.isStill(alice, active: "npub1bob", owner: "npub1owner"))
        // "" is the owner.
        XCTAssertFalse(PostingAccount.isStill(alice, active: "", owner: "npub1owner"))
        XCTAssertTrue(PostingAccount.isStill(alice, active: "", owner: "npub1alice"))
    }

    /// The forms are views, so their use of it is read from the source.
    func testEveryFormKeepsTheAccountItWasOpenedAs() throws {
        for file in ["Views/DivineComposeView.swift", "Views/MarketplaceSellView.swift", "Views/LongFormComposeView.swift"] {
            let text = try source(file)
            XCTAssertTrue(text.contains("let lock = openedAs ?? ModePostPublisher.lockAccount("), file)
            let uploads = text.components(separatedBy: "ModePostPublisher.upload(").count - 1
            let checks = text.components(separatedBy: "ModePostPublisher.checkStill(lock)").count - 1
            XCTAssertEqual(checks, uploads, "\(file): each upload is checked first")
        }
        for file in ["Views/Audio/Publish/NewSongView.swift", "Views/Audio/Publish/AlbumPublishForm.swift"] {
            let text = try source(file)
            XCTAssertTrue(text.contains("Button(action: publishAsOpened)"), file)
            XCTAssertTrue(text.contains("try ModePostPublisher.checkStill(openedAs)"), file)
        }
        for file in ["Views/DivineComposeView.swift", "Views/MarketplaceSellView.swift",
                     "Views/Audio/Publish/NewSongView.swift", "Views/Audio/Publish/AlbumPublishForm.swift"] {
            XCTAssertTrue(try source(file).contains("if openedAs == nil { openedAs = ModePostPublisher.lockAccount("), file)
        }
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
