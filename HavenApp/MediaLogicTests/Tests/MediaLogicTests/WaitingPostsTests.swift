import XCTest
@testable import MediaLogic

/// A post whose photo is only on the home vault waits for the public upload,
/// and the feed says so.
final class WaitingPostsTests: XCTestCase {
    private func post(_ body: String = "Hi", media: Int = 1) -> QueuedMediaPost {
        QueuedMediaPost(accountNpub: "npub1x", body: body,
                        media: Array(repeating: .init(sha256: "aa", mimeType: "image/jpeg", url: nil), count: media),
                        quoteSuffix: nil, baseTags: [])
    }

    func testTheFeedSaysHowManyWait() {
        XCTAssertNil(WaitingPosts.line([]))
        XCTAssertEqual(WaitingPosts.line([post()]), "1 post is waiting for its photo or video to upload")
        XCTAssertEqual(WaitingPosts.line([post(), post()]), "2 posts are waiting for their photos or videos to upload")
    }

    func testAStoppedPostAsksForThePerson() {
        var stopped = post()
        stopped.fileGone = true
        XCTAssertEqual(WaitingPosts.line([post(), stopped]), "1 post couldn't be sent and needs you")
    }

    func testAPostWithoutWordsIsNamedByItsPhotos() {
        XCTAssertEqual(WaitingPosts.title(post("Look")), "Look")
        XCTAssertEqual(WaitingPosts.title(post(" \n", media: 2)), "2 photos or videos")
    }

    func testThePhoneUploadsItselfOnlyAfterTheVaultHadItsChance() {
        let now = Date()
        XCTAssertFalse(HomeVaultLogic.phoneUploadsItself(waitingSince: nil, now: now), "still in the composer")
        XCTAssertFalse(HomeVaultLogic.phoneUploadsItself(waitingSince: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(HomeVaultLogic.phoneUploadsItself(waitingSince: now.addingTimeInterval(-HomeVaultLogic.forwardFallbackDelay), now: now))
    }

    func testNoPostLinksAFileThatIsOnlyOnTheHomeVault() throws {
        let upload = try AppSource.read("Services/Blossom/BlossomService+Mirroring.swift")
        XCTAssertFalse(upload.contains("kioskOnlyLink"))
        let passedOn = try AppSource.part(of: "Services/Blossom/BlossomService+Mirroring.swift", from: "func passedOnLink(", to: "func mirrorFromLocal(")
        XCTAssertTrue(passedOn.contains("== .present { return link }"), "the link counts once the server has the file")
        XCTAssertTrue(try AppSource.read("Services/MediaPostQueue.swift").contains("waitingSince: post.createdAt"))
        XCTAssertTrue(try AppSource.read("Views/Feed/FeedView+FeedList.swift").contains("WaitingPostsBanner()"))
    }
}
