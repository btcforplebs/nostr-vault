import XCTest
@testable import MediaLogic

/// A post for picked relays only carries the mark its owner's Vaults read
/// (haven-go `picked_only.go`), and nothing sends one without it.
final class PickedOnlyMarkTests: XCTestCase {
    private let relays = ["wss://one.example"]
    private let mark = ["nostr-vault", "picked-relays-only"]

    func testOnlyAPostForPickedRelaysIsMarked() {
        XCTAssertEqual(PickedOnlyMark.tags(for: relays), [mark])
        XCTAssertEqual(PickedOnlyMark.tags(for: []), [mark], "none picked is not everywhere")
        XCTAssertEqual(PickedOnlyMark.tags(for: nil), [])
        XCTAssertTrue(PickedOnlyMark.isOn([["p", "a"], mark]))
        XCTAssertFalse(PickedOnlyMark.isOn([["nostr-vault"], ["t", "picked-relays-only"], []]))
    }

    /// The three must read the same tag.
    func testTheVaultAndAndroidUseTheSameMark() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["haven-go/picked_only.go", "NostrVault/app/src/main/java/com/nostrvault/data/model/PickedOnlyMark.kt"] {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains(#""nostr-vault", "picked-relays-only""#), file)
        }
    }

    /// Also one an older build queued, whose saved tags have no mark.
    func testAWaitingPostIsMarkedWhenItGoesOut() throws {
        func tags(_ relays: [String]?) throws -> [[String]] {
            let post = QueuedMediaPost(accountNpub: "npub1me", body: "gm", media: [], quoteSuffix: nil, baseTags: [["p", "a"]], targetRelays: relays)
            return try XCTUnwrap(post.assembled()).tags
        }
        XCTAssertEqual(try tags(relays), [["p", "a"], mark])
        XCTAssertEqual(try tags(nil), [["p", "a"]])
    }

    func testTheComposerMarksBeforeSigningAndNothingGoesOutWithout() throws {
        let posting = try AppSource.read("Views/Compose/ComposeView+Posting.swift")
        let marked = try XCTUnwrap(posting.range(of: "PickedOnlyMark.tags(for: effectiveTargetRelays)"))
        let signed = try XCTUnwrap(posting.range(of: "mineAndSignEventAsync("))
        XCTAssertLessThan(marked.lowerBound, signed.lowerBound)
        let strict = try AppSource.read("Services/StrictRelayPost.swift")
        let guarded = try XCTUnwrap(strict.range(of: "guard PickedOnlyMark.isOn(event.tags)"))
        let sent = try XCTUnwrap(strict.range(of: "broadcastRawEvent("))
        XCTAssertLessThan(guarded.lowerBound, sent.lowerBound)
    }

    func testSharingAGroupsStreamAndUndeleteStayOnTheRelay() throws {
        XCTAssertTrue(try AppSource.read("Views/Live/LiveStreamPlayerView+Extras.swift")
            .contains("targetRelays: stream.groupRelay.map { [$0] }"))
        let undelete = try AppSource.part(of: "Services/Nostr/NostrService+DeletedPosts.swift", from: "func undelete(", to: "postEvent(event)")
        XCTAssertTrue(undelete.contains("!PickedOnlyMark.isOn(post.tags) else { return false }"))
    }
}
