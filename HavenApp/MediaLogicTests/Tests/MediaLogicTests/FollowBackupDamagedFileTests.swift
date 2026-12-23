import XCTest
@testable import MediaLogic

/// A follow list backup file that could not be read loaded as empty, and the
/// next save wrote over it: up to 50 saved lists gone. Damaged is set aside,
/// locked is left alone, missing is a first start.
@MainActor
final class FollowBackupDamagedFileTests: XCTestCase {
    private let me = "npub1me", other = "npub1other"
    private let cut = Data(#"{"snapshots":[{"id":"11111111-1111-1111-1111-1111"#.utf8)
    private var folder: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        folder = fm.temporaryDirectory.appendingPathComponent("follow-damaged-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? allow(0o700, folder)
        try? fm.removeItem(at: folder)
    }

    private func file(_ npub: String) -> URL { folder.appendingPathComponent("following_snapshots_\(npub).json") }

    private func allow(_ mode: Int, _ url: URL) throws {
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func save(_ service: FollowingBackupService, _ people: String..., at: Int64 = 1, for npub: String? = nil) {
        service.maybeCreateSnapshot(pubkeys: people, pTags: people.map { ["p", $0] }, contactListContent: "",
                                    contactListCreatedAt: at, forAccountKey: npub ?? me)
    }

    /// What the next launch reads, once every save on its way has landed.
    private func onDisk(after service: FollowingBackupService, _ npub: String? = nil) -> [[String]] {
        service.loadSnapshots(forAccountKey: npub ?? me)
        let next = FollowingBackupService(directory: folder)
        next.loadSnapshots(forAccountKey: npub ?? me)
        return next.snapshots.map(\.pubkeys)
    }

    /// The contents of everything set aside for an account.
    private func aside(_ npub: String? = nil) throws -> Set<Data> {
        let prefix = "following_snapshots_\(npub ?? me).unreadable-"
        let names = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(prefix) }
        return Set(try names.map { try Data(contentsOf: folder.appendingPathComponent($0)) })
    }

    // MARK: Damaged

    func testADamagedFileIsSetAsideAndTheNextSaveStartsANewOne() throws {
        for damaged in [cut, Data(), Data("{}".utf8)] {
            try damaged.write(to: file(me))
            let service = FollowingBackupService(directory: folder)
            service.loadSnapshots(forAccountKey: me)
            save(service, "p1")
            save(service, "p1", "p2")
            XCTAssertEqual(onDisk(after: service), [["p1"], ["p1", "p2"]])
            XCTAssertTrue(try aside().contains(damaged), "kept byte for byte")
        }
        XCTAssertEqual(try aside().count, 3)
    }

    func testASecondDamagedFileDoesNotReplaceTheFirst() throws {
        let files = (1...4).map { cut + Data("\($0)".utf8) }
        for damaged in files { // all within a second or two: the names must still differ
            try damaged.write(to: file(me))
            FollowingBackupService(directory: folder).loadSnapshots(forAccountKey: me)
        }
        XCTAssertEqual(try aside(), Set(files))
    }

    func testNothingIsSavedWhileTheDamagedFileCannotBeSetAside() throws {
        try cut.write(to: file(me))
        try allow(0o500, folder) // no renames in here
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        save(service, "p1")
        XCTAssertEqual(service.snapshots.count, 0, "never shown as saved")
        try allow(0o700, folder)
        XCTAssertEqual(try Data(contentsOf: file(me)), cut)

        save(service, "p2")
        XCTAssertEqual(onDisk(after: service), [["p2"]], "saving works again by itself")
        XCTAssertEqual(try aside(), [cut])
    }

    // MARK: Locked

    func testALockedFileStaysWhereItIsAndIsNotSavedOver() throws {
        let first = FollowingBackupService(directory: folder)
        save(first, "p1")
        save(first, "p1", "p2", at: 2)
        XCTAssertEqual(onDisk(after: first).count, 2)
        let before = try Data(contentsOf: file(me))

        try allow(0o000, file(me))
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        save(service, "p3", at: 3)
        service.deleteSnapshot(id: UUID(), forAccountKey: me)
        service.loadSnapshots(forAccountKey: me) // waits for any save on its way
        try allow(0o600, file(me))
        XCTAssertEqual(try Data(contentsOf: file(me)), before)
        XCTAssertEqual(try aside(), [])

        XCTAssertEqual(service.latestContactListCreatedAt(forAccountKey: me), 2, "read again once it opens")
        save(service, "p3", at: 3)
        XCTAssertEqual(onDisk(after: service), [["p1"], ["p1", "p2"], ["p3"]])
    }

    /// The list comes in right after the file opens, with no load in between.
    func testASaveReadsAFileThatWasLockedAtLaunchFirst() throws {
        let first = FollowingBackupService(directory: folder)
        save(first, "p1")
        XCTAssertEqual(onDisk(after: first), [["p1"]])
        try allow(0o000, file(me))
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        try allow(0o600, file(me))
        save(service, "p2")
        XCTAssertEqual(onDisk(after: service), [["p1"], ["p2"]])
    }

    /// A folder that can't be opened hides the file: that is not "missing".
    func testAFileHiddenByALockedFolderIsNotAFirstStart() throws {
        let first = FollowingBackupService(directory: folder)
        save(first, "p1")
        XCTAssertEqual(onDisk(after: first), [["p1"]])
        try allow(0o000, folder)
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        try allow(0o700, folder)
        save(service, "p2")
        XCTAssertEqual(onDisk(after: service), [["p1"], ["p2"]])
    }

    // MARK: Missing, and other accounts

    func testAMissingFileIsANormalFirstStart() throws {
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        XCTAssertEqual(service.snapshots.count, 0)
        save(service, "p1")
        XCTAssertEqual(onDisk(after: service), [["p1"]])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [file(me).lastPathComponent], "nothing set aside")
    }

    func testOneAccountsFileNeverAffectsAnothers() throws {
        let first = FollowingBackupService(directory: folder)
        save(first, "x", for: other)
        XCTAssertEqual(onDisk(after: first, other), [["x"]])
        let before = try Data(contentsOf: file(other))

        try cut.write(to: file(me))
        let service = FollowingBackupService(directory: folder)
        service.loadSnapshots(forAccountKey: me)
        XCTAssertEqual(try Data(contentsOf: file(other)), before)
        XCTAssertEqual(try aside(other), [])

        // Locked for one account: the other still loads and saves.
        try Data("x".utf8).write(to: file(me))
        try allow(0o000, file(me))
        service.loadSnapshots(forAccountKey: me)
        save(service, "y", at: 2, for: other)
        XCTAssertEqual(onDisk(after: service, other), [["x"], ["y"]])
        save(service, "p1")
        XCTAssertEqual(service.snapshots.count, 0)
        XCTAssertEqual(onDisk(after: service, other), [["x"], ["y"]])
        XCTAssertEqual(try aside(), [cut])
    }
}
