import XCTest
@testable import MediaLogic

/// The draft of a refused profile save was never cleared: after a later save
/// that worked, Edit Profile opened with the old text and Save published it.
final class ProfileDraftTests: XCTestCase {
    func testAGoodSaveEndsTheDraft() {
        var draft = ProfileDraft()
        draft.saved()
        XCTAssertTrue(draft.refused(save: 1, shown: ["name": "Ann"], edited: ["name": "Anna"]))
        XCTAssertEqual(draft.unsaved, ["name": "Anna"])
        draft.saved()
        XCTAssertNil(draft.unsaved)
    }

    func testALateRefusalOfAnOlderSaveIsIgnored() {
        var draft = ProfileDraft()
        draft.saved()
        draft.saved()
        XCTAssertFalse(draft.refused(save: 1, shown: [:], edited: ["name": "old"]))
        XCTAssertNil(draft.unsaved)
    }

    func testDiscardForgetsTheDraftButNotALaterRefusal() {
        var draft = ProfileDraft()
        draft.saved()
        _ = draft.refused(save: 1, shown: ["name": "Ann"], edited: ["name": "Anna"])
        draft.discarded()
        XCTAssertNil(draft.unsaved)
        draft.saved()
        XCTAssertTrue(draft.refused(save: 2, shown: ["name": "Ann"], edited: ["name": "Annie"]))
        XCTAssertEqual(draft.unsaved, ["name": "Annie"])
    }

    func testOnlyWhatWasTypedIsKept() {
        var draft = ProfileDraft()
        draft.saved()
        _ = draft.refused(save: 1, shown: ["name": "Ann", "about": "hi", "website": "x"],
                          edited: ["name": "Anna", "about": "hi", "website": "", "nip05": ""])
        XCTAssertEqual(draft.unsaved, ["name": "Anna", "website": ""], "about may have changed elsewhere since")
    }

    func testTheProfilePageUsesIt() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views/Profile/MyProfileView.swift")
        let view = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(view.contains("onSave: { draft.saved(); applyProfileUpdate($0) }"))
        XCTAssertTrue(view.contains("guard draft.refused(save: save, shown: shown, edited: edited) else { return }"))
    }
}
