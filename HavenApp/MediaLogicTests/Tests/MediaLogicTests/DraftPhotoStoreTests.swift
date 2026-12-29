import XCTest
@testable import MediaLogic

/// Save Draft keeps the photos and videos that have no link yet, and opening
/// the draft brings them back.
final class DraftPhotoStoreTests: XCTestCase {
    private var directory: URL!
    private var store: DraftPhotoStore!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("draft-photos-\(UUID().uuidString)", isDirectory: true)
        store = DraftPhotoStore(directory: directory)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func photo(_ offset: Int? = 5) -> DraftPhoto { DraftPhoto(id: UUID(), type: "public.jpeg", offset: offset) }

    private func bytes(_ draft: String) -> [Data?] {
        DraftPhotoStore(directory: directory).photos(draftId: draft).map { $0.file.flatMap { try? Data(contentsOf: $0) } }
    }

    func testAPhotoComesBackAfterARestart() {
        let one = photo()
        XCTAssertTrue(store.save([(one, .data(Data("one".utf8)))], draftId: "d1", account: "aa"))
        let back = DraftPhotoStore(directory: directory).photos(draftId: "d1")
        XCTAssertEqual(back.map(\.photo), [one])
        XCTAssertEqual(bytes("d1"), [Data("one".utf8)])
        XCTAssertEqual(store.photos(draftId: "d2").count, 0)
    }

    func testAVideoIsCopiedSoTheComposerCanDeleteItsOwn() throws {
        let video = directory.appendingPathExtension("mp4")
        try Data("clip".utf8).write(to: video)
        store.save([(photo(), .file(video))], draftId: "d1", account: "aa")
        try FileManager.default.removeItem(at: video)
        XCTAssertEqual(bytes("d1"), [Data("clip".utf8)])
    }

    func testAPhotoThatGotItsLinkLeavesTheDraftsFiles() {
        let one = photo(), two = photo(nil)
        store.save([(one, .data(Data("one".utf8))), (two, .data(Data("two".utf8)))], draftId: "d1", account: "aa")
        store.save([(two, .data(Data("two".utf8)))], draftId: "d1", account: "aa")
        XCTAssertEqual(store.photos(draftId: "d1").map(\.photo), [two])
        store.save([], draftId: "d1", account: "aa")
        XCTAssertEqual(store.photos(draftId: "d1").count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testAPhotoThatCantBeReadIsReportedAndTheOthersStay() {
        let gone = URL(fileURLWithPath: "/nonexistent/clip.mp4"), kept = photo()
        XCTAssertFalse(store.save([(photo(), .file(gone)), (kept, .data(Data("k".utf8)))], draftId: "d1", account: "aa"))
        XCTAssertEqual(store.photos(draftId: "d1").map(\.photo), [kept])
    }

    func testAVaultPickIsKeptByNameOnly() {
        var pick = photo()
        pick.vaultFile = "abc.jpg"
        XCTAssertTrue(store.save([(pick, .none)], draftId: "d1", account: "aa"))
        let back = store.photos(draftId: "d1")
        XCTAssertEqual(back.first?.photo, pick)
        XCTAssertNil(back.first?.file)
    }

    func testAnAccountSwitchWhileWritingMovesThePhotos() {
        let one = photo()
        store.save([(one, .data(Data("one".utf8)))], draftId: "d1", account: "aa")
        store.save([(one, .data(Data("one".utf8)))], draftId: "d1", account: "bb")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["bb_d1"])
        XCTAssertEqual(bytes("d1"), [Data("one".utf8)])
    }

    func testADraftIdFromARelayNeverNamesAnotherFolder() {
        let outside = directory.deletingLastPathComponent().appendingPathComponent("keep-\(UUID().uuidString)")
        try? Data("x".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        store.save([(photo(), .data(Data("one".utf8)))], draftId: "d1", account: "aa")
        store.delete(draftId: "../../\(outside.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertEqual(store.photos(draftId: "d1").count, 1)
    }

    // MARK: Hosted photos travel in the draft itself

    func testAHostedPhotoComesBackFromTheDraftsTags() {
        let url = "https://media.example/\(String(repeating: "a", count: 64)).jpg"
        let tags = NoteTagging.imetaTags(for: [.init(url: url, mimeType: "image/jpeg", sha256: nil, pixelWidth: nil, pixelHeight: nil, alt: nil, byteCount: nil)])
        XCTAssertEqual(PendingPostEdit.media(fromTags: [["d", "x"]] + tags, in: "Look\n\(url)").map(\.url), [url])
    }

    // MARK: Wiring

    func testEverySaveKeepsThePhotosAndOpeningBringsThemBack() throws {
        let drafts = try AppSource.read("Views/Compose/ComposeView+Drafts.swift")
        let save = try AppSource.part(of: "Views/Compose/ComposeView+Drafts.swift", from: "func saveDraftAndDismiss()", to: "private func syncDraft()")
        let kept = try XCTUnwrap(save.range(of: "keepDraft(")), stopped = try XCTUnwrap(save.range(of: "withdraw("))
        XCTAssertLessThan(kept.lowerBound, stopped.lowerBound, "withdrawn before they were kept")
        XCTAssertTrue(drafts.contains("restorePhotos(of: draft)"))
        XCTAssertTrue(drafts.contains("hasSavableContent = !attachments.isEmpty ||"), "a note with only a photo closed without asking")
        XCTAssertTrue(try AppSource.read("Views/Compose/ComposeView+Posting.swift").contains("keepDraft(durable: true, author: lockedHex)"))
        XCTAssertTrue(try AppSource.read("Views/Compose/ComposeView.swift").contains("keepDraftIfSwipedAway()"))
        XCTAssertTrue(try AppSource.part(of: "Services/DraftService.swift", from: "func deleteDraft(", to: "// Attempt relay-side")
            .contains("DraftPhotoStore.shared.delete("))
    }
}
