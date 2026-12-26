import XCTest
@testable import MediaLogic

/// A post or draft meant for chosen relays keeps only those, through the
/// waiting queue, a saved draft and a restart.
final class ChosenRelaysTests: XCTestCase {
    private let relays = ["wss://one.example", "wss://two.example"]

    private func waiting(_ relays: [String]?) -> QueuedMediaPost {
        QueuedMediaPost(accountNpub: "npub1me", body: "gm", media: [], quoteSuffix: nil, baseTags: [], targetRelays: relays)
    }

    // MARK: - The waiting queue

    func testAWaitingPostKeepsItsRelaysAfterARestart() throws {
        let back = try JSONDecoder().decode([QueuedMediaPost].self, from: JSONEncoder().encode([waiting(relays), waiting([]), waiting(nil)]))
        XCTAssertEqual(back.map { PostRoute.decide(targetRelays: $0.targetRelays) }, [.only(relays), .only([]), .normal])
    }

    /// Exactly what the build before this one wrote to queued-media-posts.json.
    func testPostsAlreadyWaitingStillLoadAndGoOutAsBefore() throws {
        let saved = """
        [{"id":"A1","createdAt":788000000,"accountNpub":"","body":"gm","media":[{"sha256":"ab","mimeType":"image/jpeg"}],
          "baseTags":[["p","abc"]],"kind":1,"powDifficulty":0,"attempts":2,"lastAttempt":788000100}]
        """
        let posts = try JSONDecoder().decode([QueuedMediaPost].self, from: Data(saved.utf8))
        XCTAssertEqual(posts.map(\.id), ["A1"])
        XCTAssertEqual(posts[0].attempts, 2)
        XCTAssertNil(posts[0].targetRelays)
        XCTAssertEqual(PostRoute.decide(targetRelays: posts[0].targetRelays), .normal)
    }

    func testTheQueueSendsByTheRouteAndTheComposerHandsItOver() throws {
        let attempt = try AppSource.part(of: "Services/MediaPostQueue.swift", from: "private func attempt(", to: "private func update(")
        let route = try XCTUnwrap(attempt.range(of: "let route = PostRoute.decide(targetRelays: post.targetRelays)"))
        let everywhere = try XCTUnwrap(attempt.range(of: "nostr.postEvent(event)"))
        XCTAssertLessThan(route.lowerBound, everywhere.lowerBound)
        XCTAssertEqual(attempt.components(separatedBy: "postEvent(event)").count, 2, "one normal send, inside the route")
        let queued = try AppSource.part(of: "Views/Compose/ComposeView+Posting.swift", from: "var waiting = QueuedMediaPost(", to: "enqueue(queued)")
        XCTAssertTrue(queued.contains("targetRelays: effectiveTargetRelays"))
    }

    // MARK: - Drafts

    func testADraftCarriesItsRelaysInItsSealedTags() async throws {
        let tags = [["d", "1"], ["k", "1"]] + DraftRelays.tags(relays)
        var sealedText = ""
        let sealed = try await DraftEnvelope.seal(content: "gm", tags: tags, updatedAt: Date(), encrypt: { sealedText = $0; return "x" })
        XCTAssertEqual(sealed.tags, [["d", "1"], ["k", "1"]], "nothing about the relays is left outside")
        XCTAssertTrue(sealedText.contains(DraftRelays.tagName))
        XCTAssertEqual(DraftRelays.read(tags), relays)
        XCTAssertEqual(DraftRelays.read(DraftRelays.tags([])), [], "none picked is not the same as everywhere")
        XCTAssertNil(DraftRelays.read([["d", "1"]] + DraftRelays.tags(nil)))
    }

    func testNothingWidensADraftMeantForChosenRelays() {
        XCTAssertEqual(DraftRelays.merged(newer: nil, older: relays), relays, "a newer copy from an app that doesn't know")
        XCTAssertEqual(DraftRelays.effective(draft: relays, composer: nil), relays, "opened in an ordinary composer")
        XCTAssertEqual(DraftRelays.effective(draft: nil, composer: relays), relays)
        XCTAssertEqual(DraftRelays.effective(draft: ["wss://a"], composer: relays), ["wss://a"])
        XCTAssertNil(DraftRelays.effective(draft: nil, composer: nil))
    }

    func testEveryDraftSaveAndLoadInTheComposerCarriesThem() throws {
        // Every save in the composer goes through keepDraft, which hands them on.
        let save = "DraftService.shared.saveDraftLocally("
        let keep = try AppSource.read("Views/Compose/ComposeView+DraftPhotos.swift")
        XCTAssertEqual(keep.components(separatedBy: save).count, 2)
        XCTAssertEqual(keep.components(separatedBy: "targetRelays: effectiveTargetRelays").count, 2)
        for file in ["ComposeView", "ComposeView+Drafts", "ComposeView+Posting"] {
            XCTAssertFalse(try AppSource.read("Views/Compose/\(file).swift").contains(save), "\(file) saves past keepDraft")
        }
        let drafts = try AppSource.read("Views/Compose/ComposeView+Drafts.swift")
        XCTAssertTrue(drafts.contains("draftTargetRelays = draft.targetRelays"))
        let post = try AppSource.read("Views/Compose/ComposeView+Posting.swift")
        XCTAssertFalse(post.contains("self.targetRelays"), "a loaded draft's relays count too")
    }
}
