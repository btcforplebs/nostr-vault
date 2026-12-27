import XCTest
@testable import MediaLogic

/// A new account's name, Edit Profile's Cancel and errors, and whose zap it is.
final class ProfileSaveFlowTests: XCTestCase {

    func testAZapIsAddedToTheAccountThatSentIt() {
        let state = EngagementTracker.InteractionState(
            likedEventIds: ["liked"], zappedEventIds: ["old": 21], retractedReactionIds: ["gone"],
            repostedEventIds: ["reposted"], account: "alice")
        let after = EngagementTracker.adding(zap: 100, on: "note", to: state)
        XCTAssertEqual(after.zappedEventIds, ["old": 21, "note": 100])
        XCTAssertEqual(after.likedEventIds, ["liked"])
        XCTAssertEqual(after.retractedReactionIds, ["gone"])
        XCTAssertEqual(after.repostedEventIds, ["reposted"])
        XCTAssertEqual(after.account, "alice")
    }

    func testTheAccountIsReadBeforeTheZapIsSent() throws {
        for path in ["Views/FeedActions.swift", "Views/NoteDetail/NoteDetailView+ThreadEngagement.swift"] {
            let src = try source(path)
            let account = try XCTUnwrap(src.range(of: "let account = feedService.loadedSnapshotNpub"), path)
            let send = try XCTUnwrap(src.range(of: "ZapService.shared.zapNote("), path)
            XCTAssertLessThan(account.lowerBound, send.lowerBound, path)
            XCTAssertFalse(src.contains("feedService.zappedEventIds[note.id] = "), path)
        }
    }

    func testANewAccountsNameGoesOutBeforeThePhotoUpload() throws {
        let src = try source("Views/SetupWizard/SetupWizardView.swift")
        let name = try XCTUnwrap(src.range(of: "let named = await publishFirstProfile("))
        let upload = try XCTUnwrap(src.range(of: "ModePostPublisher.upload("))
        XCTAssertLessThan(name.lowerBound, upload.lowerBound)
    }

    func testThePhotoKeepsWhatWasSavedDuringItsUpload() throws {
        let saved = ProfileMetadataMerge.parseContent(#"{"name":"Ann","about":"bio","lud16":"a@b.c","bot":false}"#)
        let filled = try XCTUnwrap(ProfileMetadataMerge.filling(["picture": "https://p/new.jpg"], into: saved))
        XCTAssertEqual(ProfileMetadataMerge.encode(filled),
                       #"{"about":"bio","bot":false,"lud16":"a@b.c","name":"Ann","picture":"https://p/new.jpg"}"#)
        // A photo or name chosen meanwhile wins; an empty one is filled.
        XCTAssertNil(ProfileMetadataMerge.filling(["picture": "https://p/new.jpg"], into: ["picture": "https://p/theirs.jpg"]))
        XCTAssertNotNil(ProfileMetadataMerge.filling(["picture": "https://p/new.jpg"], into: ["picture": " "]))
        let both = ProfileMetadataMerge.filling(["name": "Ann", "picture": "https://p/new.jpg"], into: ["name": "Anna"])
        XCTAssertEqual(both?["name"] as? String, "Anna")
        XCTAssertEqual(both?["picture"] as? String, "https://p/new.jpg")
        XCTAssertNil(ProfileMetadataMerge.filling([:], into: saved))
    }

    func testThePhotoBuildsOnTheNewestProfileOrNotAtAll() {
        func base(_ found: Int64?, none: Bool = false, sent: Int64?, shown: Int64?) -> ProfileMetadataMerge.FillBase {
            ProfileMetadataMerge.fillBase(found: found, confirmedNone: none, sent: sent, shown: shown)
        }
        XCTAssertEqual(base(20, sent: 10, shown: 20), .found, "edited during the upload")
        XCTAssertEqual(base(10, sent: 10, shown: nil), .found)
        XCTAssertEqual(base(nil, none: true, sent: 10, shown: 10), .sent, "the name hasn't reached them yet")
        XCTAssertEqual(base(5, sent: 10, shown: 10), .sent)
        XCTAssertEqual(base(nil, none: true, sent: nil, shown: nil), .none)
        XCTAssertEqual(base(nil, sent: 10, shown: 10), .unknown, "the relays couldn't be read")
        XCTAssertEqual(base(10, sent: 10, shown: 20), .unknown, "an edit made here hasn't reached them")
        XCTAssertEqual(base(nil, none: true, sent: 10, shown: 20), .unknown)
    }

    func testThePhotoStepReadsTheProfileFirst() throws {
        let src = try source("Views/SetupWizard/SetupWizardView.swift")
        let start = try XCTUnwrap(src.range(of: "private func fillFirstProfile("))
        let body = src[start.lowerBound...]
        let read = try XCTUnwrap(body.range(of: "lookupNewestReplaceable(kind: 0"))
        let send = try XCTUnwrap(body.range(of: "publishFirstProfile(filled, tags: base?.tags ?? []"))
        XCTAssertLessThan(read.lowerBound, send.lowerBound)
        // The wizard's own fields go out alone only the first time.
        XCTAssertEqual(src.components(separatedBy: "await publishFirstProfile(").count - 1, 2)
        XCTAssertTrue(src.contains("await fillFirstProfile(profile, as: ownerNpub, hex: ownerHex, named: named)"))
    }

    /// The photo was dropped without a word when no server took it.
    func testAPhotoThatIsNotAddedIsSaid() throws {
        let src = try source("Views/SetupWizard/SetupWizardView.swift")
        let upload = try XCTUnwrap(src.range(of: "ModePostPublisher.upload("))
        let next = try XCTUnwrap(src.range(of: "await fillFirstProfile(profile"))
        XCTAssertTrue(src[upload.lowerBound..<next.lowerBound].contains("} else {\n                    ErrorNotificationManager.shared.show("))
        XCTAssertTrue(src.contains("after: base) == nil {\n            ErrorNotificationManager.shared.show("), "not signed")
    }

    func testCancelStopsTheProfileSave() throws {
        let src = try source("Views/Profile/ProfileEditView.swift")
        XCTAssertTrue(src.contains("Button(\"Cancel\", action: leave)"))
        XCTAssertTrue(src.contains("private func close() {\n        saveTask?.cancel()\n        performDismiss()"))
        // Once before the signature, once before it is sent.
        let checks = src.components(separatedBy: "guard !Task.isCancelled else { return .failure(cancelled) }")
        guard checks.count == 3 else { return XCTFail("\(checks.count - 1) cancel checks") }
        XCTAssertTrue(checks[1].contains("signEventAsync(kind: 0"))
        XCTAssertTrue(checks[2].contains("nostrService.postEvent(signed"))
    }

    /// Cancel dropped typed text without a word, and a swipe did nothing.
    func testLeavingAChangedFormAsksFirst() throws {
        let src = try source("Views/Profile/ProfileEditView.swift")
        XCTAssertTrue(src.contains("if hasChanges || uploading != nil { confirmingDiscard = true } else { close() }"))
        XCTAssertTrue(src.contains(".asksBeforeSwipe(hasChanges || isSaving || uploading != nil, ask: leave)"))
        XCTAssertTrue(src.contains("Button(\"Discard\", role: .destructive) { onDiscard?(); close(); goAfterDiscard?() }"))
        XCTAssertTrue(try source("Views/Profile/MyProfileView.swift").contains("onDiscard: { draft.discarded() }"))
    }

    func testASaveErrorShowsAboveTheForm() throws {
        let src = try source("Views/Profile/ProfileEditView.swift")
        let error = try XCTUnwrap(src.range(of: "if let err = errorMessage"))
        let form = try XCTUnwrap(src.range(of: "ScrollView {"))
        XCTAssertLessThan(error.lowerBound, form.lowerBound)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
