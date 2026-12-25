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

    func testCancelStopsTheProfileSave() throws {
        let src = try source("Views/Profile/ProfileEditView.swift")
        XCTAssertTrue(src.contains("Button(\"Cancel\") { saveTask?.cancel(); performDismiss() }"))
        // Once before the signature, once before it is sent.
        let checks = src.components(separatedBy: "guard !Task.isCancelled else { return .failure(cancelled) }")
        guard checks.count == 3 else { return XCTFail("\(checks.count - 1) cancel checks") }
        XCTAssertTrue(checks[1].contains("signEventAsync(kind: 0"))
        XCTAssertTrue(checks[2].contains("nostrService.postEvent(signed"))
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
