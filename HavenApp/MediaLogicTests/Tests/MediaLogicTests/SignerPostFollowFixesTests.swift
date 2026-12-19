import XCTest
@testable import MediaLogic

/// meshign#33 (NV 3.5.3 139 over a FIPS bunker): a signer that never answers
/// is reported within 30 s with Try Again; your new post lands on your own
/// profile at once; a follow whose publish fails shows only the error.
final class SignerPostFollowFixesTests: XCTestCase {
    private struct Boom: Error, Equatable {}

    @MainActor
    func testDeadlineAnswersWhenTheSignerNeverDoes() async {
        var deadlineRan = 0
        let start = Date()
        do {
            _ = try await SignerAnswerDeadline.race(seconds: 0.2, timeoutError: Boom(),
                                                    onDeadline: { deadlineRan += 1 }) { () async throws -> String in
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "late"
            }
            XCTFail("a signer that never answers must not hold the post")
        } catch {
            XCTAssertEqual(error as? Boom, Boom())
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(deadlineRan, 1)
    }

    @MainActor
    func testAnswerInTimeWinsAndDeadlineNeverRuns() async throws {
        var deadlineRan = false
        let answer = try await SignerAnswerDeadline.race(seconds: 1, timeoutError: Boom(),
                                                         onDeadline: { deadlineRan = true }) { "signed" }
        XCTAssertEqual(answer, "signed")
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertFalse(deadlineRan)
    }

    @MainActor
    func testSignerErrorPassesThrough() async {
        struct Rejected: Error {}
        do {
            _ = try await SignerAnswerDeadline.race(seconds: 5, timeoutError: Boom()) { () async throws -> String in
                throw Rejected()
            }
            XCTFail()
        } catch {
            XCTAssertTrue(error is Rejected)
        }
    }

    func testUserActionDeadlineIsThirtySeconds() {
        XCTAssertEqual(SignerAnswerDeadline.userActionSeconds, 30)
        XCTAssertEqual(SignerAnswerDeadline.fipsUserActionSeconds, 60)
    }

    /// A locked phone over FIPS takes about 40 s to wake and still signs; a
    /// relay signer keeps 30 s (Tron, #3940).
    func testFipsSignerGetsLongerThanTheWake() {
        let relay = "bunker://\(String(repeating: "a", count: 64))?relay=wss://relay.example.com"
        let fips = "bunker://\(String(repeating: "a", count: 64))?fips=npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq&fips_port=4846"
        XCTAssertEqual(SignerAnswerDeadline.userActionSeconds(bunkerLink: relay), 30)
        XCTAssertEqual(SignerAnswerDeadline.userActionSeconds(bunkerLink: fips), 60)
        XCTAssertGreaterThan(SignerAnswerDeadline.userActionSeconds(bunkerLink: fips), 40, "over the measured wake")
        XCTAssertEqual(SignerAnswerDeadline.userActionSeconds(bunkerLink: ""), 30)
    }

    func testPostFailureKeepsTheNoteAndSaysWhy() {
        XCTAssertEqual(SignerPostFailure.message("Your signer didn't answer in 30 seconds."),
                       "Your signer didn't answer in 30 seconds. Your note is still here and saved as a draft.")
        XCTAssertEqual(SignerPostFailure.message(nil),
                       "Your signer didn't sign it. Your note is still here and saved as a draft.")
        XCTAssertEqual(SignerPostFailure.message("  "), SignerPostFailure.message(nil))
    }

    func testOwnPostJoinsOnlyYourProfileOnce() {
        XCTAssertTrue(OwnPostedNote.belongs(author: "ABC", id: "n1", onProfileOf: "abc", have: ["n0"]))
        XCTAssertFalse(OwnPostedNote.belongs(author: "abc", id: "n1", onProfileOf: "abc", have: ["n1"]))
        XCTAssertFalse(OwnPostedNote.belongs(author: "abc", id: "n1", onProfileOf: "def", have: [String]()))
        XCTAssertFalse(OwnPostedNote.belongs(author: "", id: "n1", onProfileOf: "", have: [String]()))
    }

    func testFailedPublishTakesDownOnlyThatConfirmation() {
        XCTAssertTrue(FollowResultSupersede.dropsPill(isFailure: false, pillSubjects: ["a"], failedSubjects: ["a"]))
        XCTAssertTrue(FollowResultSupersede.dropsPill(isFailure: false, pillSubjects: ["a"], failedSubjects: ["a", "b"]))
        XCTAssertFalse(FollowResultSupersede.dropsPill(isFailure: false, pillSubjects: ["c"], failedSubjects: ["a"]))
        XCTAssertFalse(FollowResultSupersede.dropsPill(isFailure: false, pillSubjects: [], failedSubjects: ["a"]))
        XCTAssertFalse(FollowResultSupersede.dropsPill(isFailure: true, pillSubjects: ["a"], failedSubjects: ["a"]))
    }

    // Wiring, read from the app's sources (the app has no test bundle).
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testWiring() throws {
        let methods = try source("HavenApp/Services/NIP46/NIP46Service+Methods.swift")
        // Each try keeps the deadline; a missed one is asked again (SignerRetry).
        XCTAssertTrue(methods.contains("return try await retry.run(\n                tryDeadline: seconds,"))
        XCTAssertTrue(methods.contains("if let stillWanted, !stillWanted() { throw NIP46Error.noAnswer(seconds: 0) }"))
        XCTAssertTrue(methods.contains("SignerAnswerDeadline.userActionSeconds(bunkerLink: ConfigService.shared.config.nip46BunkerURI)"))
        let posting = try source("HavenApp/Views/Compose/ComposeView+Posting.swift")
        XCTAssertTrue(posting.contains("errorOffersRetry = true"))
        XCTAssertTrue(posting.contains("NotificationCenter.default.post(name: .havenOwnNotePosted, object: feedNote)"))
        let compose = try source("HavenApp/Views/Compose/ComposeView.swift")
        XCTAssertTrue(compose.contains("Button(\"Try Again\")"))
        XCTAssertTrue(compose.contains(".interactiveDismissDisabled(isPosting)"))
        XCTAssertTrue(try source("HavenApp/Views/Profile/ProfileFeedLoader.swift").contains("publisher(for: .havenOwnNotePosted)"))
        let pending = try source("HavenApp/Services/PendingPostManager.swift")
        XCTAssertFalse(pending.contains("            FeedService.shared.removeNote(id: event.id)\n"),
                       "an undone post must leave the profile too (withdraw)")
        let card = try source("HavenApp/Views/Tutorials/FeedProfileCard.swift")
        XCTAssertTrue(card.contains("FollowNotificationManager.shared.publishFailed(subjects:"))
    }
}
