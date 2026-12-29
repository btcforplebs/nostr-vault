import XCTest
@testable import MediaLogic

/// "Replace" in the save panel deleted the old backup before the new one was
/// written: a full drive left neither.
final class BackupFileReplaceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String?) throws -> URL {
        let url = folder.appendingPathComponent(name)
        if let text { try Data(text.utf8).write(to: url) }
        return url
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testTheOldBackupStaysWhenTheNewOneCantBeWritten() throws {
        let old = try file("backup.zip", "old")
        XCTAssertThrowsError(try BackupFileReplace.move(try file("missing.zip", nil), to: old))
        XCTAssertEqual(text(old), "old")
    }

    /// A drive that fills up partway through.
    func testTheOldBackupStaysWhenTheCopyStopsHalfway() throws {
        final class FullDrive: FileManager {
            override func copyItem(at source: URL, to target: URL) throws {
                try Data("ne".utf8).write(to: target)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            override func moveItem(at source: URL, to target: URL) throws { try copyItem(at: source, to: target) }
        }
        let old = try file("backup.zip", "old"), new = try file("new.zip", "new")
        XCTAssertThrowsError(try BackupFileReplace.move(new, to: old, files: FullDrive()))
        XCTAssertEqual(text(old), "old")
        XCTAssertEqual(text(new), "new")
        let fresh = folder.appendingPathComponent("fresh.zip")
        XCTAssertThrowsError(try BackupFileReplace.move(new, to: fresh, files: FullDrive()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path), "half a file is not left looking like a backup")
    }

    func testReplaceAndFirstSave() throws {
        let old = try file("backup.zip", "old")
        try BackupFileReplace.move(try file("new.zip", "new"), to: old)
        XCTAssertEqual(text(old), "new")
        let fresh = folder.appendingPathComponent("fresh.zip")
        try BackupFileReplace.move(try file("new2.zip", "new2"), to: fresh)
        XCTAssertEqual(text(fresh), "new2")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["backup.zip", "fresh.zip"])
    }

    /// Every page that saves a backup file: Settings, the Vault Dashboard.
    func testEverySavePanelUsesIt() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views")
        for page in ["Settings/BackupSettingsView.swift", "Dashboard/VaultExporter.swift"] {
            let view = try String(contentsOf: app.appendingPathComponent(page), encoding: .utf8)
            XCTAssertTrue(view.contains("try BackupFileReplace.move("), page)
            XCTAssertFalse(view.contains("removeItem(at: destURL)"), page)
        }
    }

    /// "Last made" on the Vault Dashboard changes only once the file is saved
    /// or shared: a full disk or Cancel leaves the old date.
    func testLastMadeWaitsForTheSavedFile() throws {
        let path = "Views/Dashboard/VaultExporter.swift"
        let page = try AppSource.read(path)
        XCTAssertEqual(page.components(separatedBy: "Backup = Date()").count - 1, 2, "one place, for notes and for media")
        XCTAssertEqual(page.components(separatedBy: "recordMade(kind)").count - 1, 2, "a save and a share")
        let finish = try AppSource.part(of: path, from: "private func finish(", to: "private func recordMade(")
        XCTAssertFalse(finish.contains("Date()"))
        XCTAssertTrue(finish.contains("try BackupFileReplace.move(URL(fileURLWithPath: tempPath), to: destURL)\n                recordMade(kind)"))
        let shared = try AppSource.part(of: path, from: "func shareEnded(", to: "func shareClosed()")
        XCTAssertTrue(shared.contains("guard completed, error == nil, let kind = sharing else { return }"))
        XCTAssertTrue(try AppSource.read("Views/Dashboard/VaultDashboardView.swift")
            .contains("BackupShareSheet(file: url) { exporter.shareEnded(completed: $0, error: $1) }"))
    }
}
