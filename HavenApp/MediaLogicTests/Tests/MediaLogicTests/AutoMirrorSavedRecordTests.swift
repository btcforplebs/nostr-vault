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

    /// Tron #4553 must-fix 1: a hand save while an automatic run is going is
    /// not put back on the record when the run's group ends.
    func testHandSaveDuringARunStaysOff() throws {
        let dir = try tempDir()
        let store = AutoMirrorSavedStore()
        store.add([a], relayDataDir: dir)
        store.savedByHand([a, b], relayDataDir: dir)
        store.add([a, b, c], relayDataDir: dir) // the run's group ends
        XCTAssertEqual(store.record(relayDataDir: dir).hashes, [c])
        XCTAssertFalse(store.contains(a, relayDataDir: dir))
        XCTAssertTrue(store.contains(c.uppercased(), relayDataDir: dir))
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
        XCTAssertTrue(clear.contains("AutoMirrorSavedStore.shared.savedByHand([sha256]"))
        XCTAssertTrue(save.contains("AutoMirrorSavedStore.automaticRun, !stored.isEmpty"))
        XCTAssertTrue(open.contains("automatic: true"))
        // Tron #4553 must-fix 1: Remove asks the record again right before the file goes;
        // a plain "Delete from this device" asks nothing.
        XCTAssertTrue(free.contains("deleteHere(sha256: hash, stillWanted: stillAutoMirrors)"))
        let stillWanted = try XCTUnwrap(clear.range(of: "guard stillWanted() else {\n            putBack()"))
        let discard = try XCTUnwrap(clear.range(of: "try store.discardSetAside(hash"))
        XCTAssertLessThan(stillWanted.lowerBound, discard.lowerBound)
        XCTAssertTrue(clear.contains("stillWanted: @Sendable () -> Bool = { true }"))
        // must-fix 2: leftovers come back at every launch, and before the prompt's list.
        XCTAssertTrue(open.contains("guard observers.isEmpty else { return }\n        BlossomService.recoverDeleteHereLeftovers()"))
        let recover = try XCTUnwrap(free.range(of: "DeviceRemovedStore.shared.recoverSetAside(relayDataDir: dir, vault: vault)"))
        let list = try XCTUnwrap(free.range(of: "removable(vaultFileNames: names)"))
        XCTAssertLessThan(recover.lowerBound, list.lowerBound)
        // must-fix 3: the probe's 10 s limit holds (no waiting for connectivity).
        XCTAssertTrue(clear.contains("try await BlossomPromptSession.shared.bytes(for: request)"))
        XCTAssertFalse(clear.contains("remoteSession.bytes(for: request)"))
        XCTAssertFalse(BlossomPromptSession.configuration.waitsForConnectivity)
        // extra: a restored backup is saved by hand.
        let restore = try read("Services/Relay/RelayProcessManager+BlossomTransfer.swift")
        XCTAssertTrue(restore.contains("AutoMirrorSavedStore.shared.savedByHand(restored.hashes"))
        XCTAssertFalse(free.contains("removeItem"), "files leave only through deleteHere")
    }
}
