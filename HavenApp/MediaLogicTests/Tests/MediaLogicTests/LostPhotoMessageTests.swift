import XCTest
@testable import MediaLogic

/// When every media server refused or lost the photo, the person hears that
/// the post isn't sent, which servers did it, and whether the app still tries.
final class LostPhotoMessageTests: XCTestCase {
    private let a = "https://a.com", b = "https://b.com"
    private let sha = String(repeating: "cd", count: 32)

    private func post() -> QueuedMediaPost {
        QueuedMediaPost(accountNpub: "npub1me", body: "gm", media: [.init(sha256: sha, mimeType: "image/jpeg", url: nil)], quoteSuffix: nil, baseTags: [])
    }
    private func lost(_ server: String) -> ServerRefusal { ServerRefusal(server: server, status: 404, lost: true) }
    private func refused(_ server: String, _ status: Int = 413, _ reason: String? = nil) -> ServerRefusal {
        ServerRefusal(server: server, status: status, reason: reason)
    }

    func testTheMessageMatchesAndroidsAndPromisesOnlyWhatIsTrue() {
        let words = "Your post wasn't sent, but it's saved. a.com and b.com didn't keep the file. Try again or add another server in Settings → Media Servers."
        XCTAssertEqual(MediaUploadOutcomeMessage.notKept([lost(a), refused(b)], triesAgain: false), words)
        XCTAssertEqual(MediaUploadOutcomeMessage.notKept([lost(a), refused(b)], triesAgain: true), words + " The app will also try again by itself.")
        let five = (1...5).map { lost("https://s\($0).com") }
        XCTAssertTrue(MediaUploadOutcomeMessage.notKept(five, triesAgain: false).contains(" s1.com, s2.com and 3 more servers didn't"))
    }

    func testALostFileKeepsTryingUntilTheLastTry() {
        var p = post()
        XCTAssertTrue(p.record([lost(a), refused(b, 413, "too large")], from: [a, b]))
        XCTAssertFalse(p.needsUser)
        p.attempts = 1
        p.lastAttempt = Date()
        XCTAssertFalse(p.isDue(at: Date()), "the composer's upload was the first try")
        XCTAssertTrue(p.waitingLine.hasPrefix("a.com said it stored the file, but it isn't there. b.com refused the file (HTTP 413: too large). The app tries again by itself, next at "), p.waitingLine)
        p.attempts = MediaPostRetry.maxAutomaticAttempts
        XCTAssertEqual(p.waitingLine, "Stopped: a.com said it stored the file, but it isn't there. b.com refused the file (HTTP 413: too large). Tap Try sending now, or add another server first.")
    }

    func testARefusalByAllStopsAtOnce() {
        var p = post()
        XCTAssertTrue(p.record([refused(b, 401), refused(a, 402, "pay first")], from: [a, b]))
        XCTAssertTrue(p.needsUser)
        XCTAssertEqual(p.refusedStatus, 402)
        XCTAssertEqual(p.waitingLine, "Stopped: a.com refused the file (HTTP 402: pay first). b.com refused the file (HTTP 401). Tap Try sending now, or add another server first.")
        p.resetForUserRetry()
        XCTAssertFalse(p.needsUser)
        XCTAssertNil(p.refusals)
    }

    func testAServerThatDidNotAnswerKeepsTodaysWords() {
        var p = post()
        for found in [[lost(a)], [lost(a), refused(b, 503)], [lost(a), refused(b, 429)], []] {
            XCTAssertFalse(p.record(found, from: [a, b]))
            XCTAssertNil(p.refusals)
            XCTAssertTrue(p.waitingLine.hasPrefix("Waiting for a media server since"))
        }
        XCTAssertFalse(p.record([lost(a)], from: []))
    }

    func testTheSameTryDoesNotSendItAgain() {
        let refusals = BlossomRefusals()
        refusals.record(sha256: sha, server: a, status: 404, lost: true)
        refusals.record(sha256: sha, server: b, status: 503)
        XCTAssertEqual(refusals.worthAsking([a, b], sha256: sha), [b])
        XCTAssertTrue(refusals.justNow(sha256: sha, now: Date().addingTimeInterval(ServerRefusal.justNow + 1)).isEmpty, "a later try asks again")
        refusals.record(sha256: sha, server: b, status: 413)
        XCTAssertEqual(refusals.justNow(sha256: sha).map(\.server), [b], "the older try's answer doesn't come back with the new one")
        refusals.clear(sha256: sha)
        XCTAssertEqual(refusals.worthAsking([a, b], sha256: sha), [a, b])
        XCTAssertFalse(MediaPostRetry.worthSecondPass(again: [], outside: [a]))
        XCTAssertFalse(MediaPostRetry.worthSecondPass(again: ["http://mac.local"], outside: [a]), "no link can come of it")
        XCTAssertTrue(MediaPostRetry.worthSecondPass(again: [b], outside: [a, b]))
        XCTAssertTrue(MediaPostRetry.worthSecondPass(again: ["http://mac.local"], outside: []), "as before")
    }

    func testTheFooterOnlyPromisesTriesForPostsThatTry() {
        var stopped = post()
        stopped.attempts = MediaPostRetry.maxAutomaticAttempts
        XCTAssertFalse(WaitingPosts.footer([stopped]).contains("by themselves"))
        XCTAssertTrue(WaitingPosts.footer([post()]).contains("These posts try again by themselves"))
        XCTAssertTrue(WaitingPosts.footer([post(), stopped]).contains("The others try again by themselves"))
    }

    func testAPostFromAnOlderBuildStillLoads() throws {
        var p = post()
        p.record([lost(a)], from: [a])
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(QueuedMediaPost.self, from: data).refusals?.map(\.server), [a])
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "refusals")
        XCTAssertNil(try JSONDecoder().decode(QueuedMediaPost.self, from: JSONSerialization.data(withJSONObject: json)).refusals)
    }

    /// A new user follows nobody yet and sees the empty screen, not the list.
    func testTheWaitingLineShowsOnTheEmptyFeed() throws {
        let root = try AppSource.read("Views/Feed/FeedView+RootContent.swift")
        for screen in ["emptyStateView", "emptyDiscoveryStateView", "emptyPopularStateView", "FeedRetryView(feedService: feedService)"] {
            XCTAssertTrue(root.contains(screen + ".waitingPostsOnTop()"), screen)
        }
    }
}
