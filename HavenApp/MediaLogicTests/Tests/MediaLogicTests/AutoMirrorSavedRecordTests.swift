import XCTest
@testable import MediaLogic

final class AutoMirrorSavedRecordTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("amsr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testRemovableIsOnlyRecordedFilesStillHere() {
        var record = AutoMirrorSavedRecord(since: Date())
        record.add(a.uppercased())
        record.add(b)
        record.add("not-a-hash")
        // a is here with an extension, b is gone, c is here but not Auto-Mirror's.
        XCTAssertEqual(record.removable(vaultFileNames: ["\(a).jpg", c, ".DS_Store", "LOCK"]), [a])
    }

    func testForgetTakesAFileOff() {
        var record = AutoMirrorSavedRecord(since: Date(), hashes: [a, b])
        record.forget(a.uppercased())
        XCTAssertEqual(record.removable(vaultFileNames: [a, b]), [b])
    }

    func testStoreStartsEmptyAndRemembersSince() throws {
        let dir = try tempDir()
        let start = Date(timeIntervalSince1970: 1_798_892_427)
        let store = AutoMirrorSavedStore(now: { start })
        let first = store.record(relayDataDir: dir)
        XCTAssertTrue(first.hashes.isEmpty, "files saved before recording are never offered")
        XCTAssertEqual(first.since, start)
        let later = AutoMirrorSavedStore(now: { start.addingTimeInterval(3600) })
        XCTAssertEqual(later.record(relayDataDir: dir).since, start, "since is kept once written")
    }

    func testAddAndForgetPersist() throws {
        let dir = try tempDir()
        AutoMirrorSavedStore().add([a, b], relayDataDir: dir)
        AutoMirrorSavedStore().forget([b], relayDataDir: dir)
        XCTAssertEqual(AutoMirrorSavedStore().record(relayDataDir: dir).hashes, [a])
    }

    func testUnreadableRecordStartsOverEmpty() throws {
        let dir = try tempDir()
        try Data("not json".utf8).write(to: AutoMirrorSavedStore.fileURL(relayDataDir: dir))
        XCTAssertTrue(AutoMirrorSavedStore().record(relayDataDir: dir).hashes.isEmpty)
    }

    func testAutomaticRunFlagReachesChildTasks() async {
        XCTAssertFalse(AutoMirrorSavedStore.automaticRun)
        let seen = await AutoMirrorSavedStore.$automaticRun.withValue(true) {
            await Task { AutoMirrorSavedStore.automaticRun }.value
        }
        XCTAssertTrue(seen, "MirrorService's Task carries the flag into autoMirrorStore")
    }

    /// The wiring that keeps a file the user saved out of the offer, and
    /// every removal going through deleteHere.
    func testWiring() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp").standardizedFileURL
        func read(_ path: String) throws -> String { try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8) }
        let upload = try read("Services/Blossom/BlossomService+LocalUpload.swift")
        let owner = try read("Services/Blossom/BlossomService+OwnerImport.swift")
        let clear = try read("Services/Blossom/BlossomService+DeleteHere.swift")
        let save = try read("Services/Blossom/BlossomService+AutoMirrorSave.swift")
        let free = try read("Services/Blossom/BlossomService+AutoMirrorFreeUp.swift")
        let open = try read("Services/AutoMirrorOnOpen.swift")
        XCTAssertTrue(upload.contains("forgetAutoMirrorSavedUnlessAutomatic(sha256)"))
        XCTAssertTrue(owner.contains("forgetAutoMirrorSavedUnlessAutomatic(sha256)"))
        XCTAssertTrue(clear.contains("AutoMirrorSavedStore.shared.forget([sha256]"))
        XCTAssertTrue(save.contains("AutoMirrorSavedStore.automaticRun, !stored.isEmpty"))
        XCTAssertTrue(open.contains("automatic: true"))
        XCTAssertTrue(free.contains("await deleteHere(sha256: hash)"))
        XCTAssertFalse(free.contains("removeItem"), "files leave only through deleteHere")
    }
}
