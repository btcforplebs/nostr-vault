import XCTest
@testable import MediaLogic

/// Audit #17: a picked backup zip is read where it is, with its scope held
/// until the reader finishes, and no restore call site copies it to temp.
final class ScopedImportFileTests: XCTestCase {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        private(set) var downloadedOnMain: Bool?
        var log: [String] { lock.withLock { entries } }
        func add(_ entry: String) { lock.withLock { entries.append(entry) } }
        func download() {
            lock.withLock { entries.append("download"); downloadedOnMain = Thread.isMainThread }
        }
    }

    private func access(_ calls: Calls, scoped: Bool, wait: TimeInterval = 0) -> ScopedImportFile.Access {
        .init(start: { _ in calls.add("start"); return scoped },
              stop: { _ in calls.add("stop") },
              download: { _ in Thread.sleep(forTimeInterval: wait); calls.download() })
    }

    @MainActor
    func testReadsInPlaceAndHoldsScopeUntilFinished() async {
        let calls = Calls()
        let url = URL(fileURLWithPath: "/picked/backup.zip")
        let finish = await withCheckedContinuation { opened in
            ScopedImportFile.read(url, access: access(calls, scoped: true)) { path, finished in
                XCTAssertEqual(path, url.path)
                opened.resume(returning: finished)
            }
        }
        XCTAssertEqual(calls.log, ["start", "download"], "scope must stay open after read returns")
        finish()
        finish()
        XCTAssertEqual(calls.log, ["start", "download", "stop"])
    }

    @MainActor
    func testUnscopedFileIsReadAndNeverStopped() async {
        let calls = Calls()
        await withCheckedContinuation { done in
            ScopedImportFile.read(URL(fileURLWithPath: "/a.zip"), access: access(calls, scoped: false)) { _, finished in
                finished()
                done.resume()
            }
        }
        XCTAssertEqual(calls.log, ["start", "download"])
    }

    /// A backup still in iCloud Drive can take minutes to come down.
    @MainActor
    func testAFileStillInTheCloudDoesNotHoldUpTheScreen() async {
        let calls = Calls()
        let asked = Date()
        await withCheckedContinuation { done in
            ScopedImportFile.read(URL(fileURLWithPath: "/a.zip"), access: access(calls, scoped: false, wait: 0.5)) { _, _ in
                XCTAssertTrue(Thread.isMainThread)
                done.resume()
            }
            XCTAssertLessThan(Date().timeIntervalSince(asked), 0.3, "read returns before the file is here")
        }
        XCTAssertEqual(calls.downloadedOnMain, false)
    }

    /// The media zip is copied before it is opened: that is off the main thread too.
    func testTheMediaZipIsCopiedOffTheMainThread() throws {
        let code = try source("Services/Relay/RelayProcessManager+BlossomTransfer.swift")
        let start = try XCTUnwrap(code.range(of: "func runBlossomImportStrippingExtensions"))
        let rest = code[start.upperBound...]
        let queue = try XCTUnwrap(rest.range(of: "DispatchQueue.global().async"))
        let copy = try XCTUnwrap(rest.range(of: "copyItem(atPath: inputPath"))
        XCTAssertLessThan(queue.lowerBound, copy.lowerBound)
    }

    /// The result stays until the next export or import.
    func testTheResultIsNotTakenAwayByATimer() throws {
        let page = try source("Views/Settings/BackupSettingsView.swift")
        XCTAssertFalse(page.contains("clearStatus"))
        XCTAssertFalse(page.contains("asyncAfter"))
        XCTAssertTrue(page.contains(#"statusMessage.hasPrefix("Import error")"#), "a file that can't be opened isn't a success")
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Every restore call site passes the path it was given, never a temp copy.
    func testNoRestoreCallSiteCopiesToTemp() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let calls = try NSRegularExpression(pattern: #"(runOwnBackupRestore|runBlossomImportStrippingExtensions)\(config:[^)]*inputPath: ([^)]+?)\)\s*\{"#)
        var sites: [String] = []
        for dir in ["HavenApp", "HavenApp-iOS"] {
            let e = FileManager.default.enumerator(at: app.appendingPathComponent(dir), includingPropertiesForKeys: nil)
            while let f = e?.nextObject() as? URL {
                guard f.pathExtension == "swift", let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let ns = text as NSString
                for m in calls.matches(in: text, range: NSRange(location: 0, length: ns.length))
                where ns.substring(with: m.range(at: 2)) != "String" {  // the declarations
                    sites.append("\(f.lastPathComponent):\(ns.substring(with: m.range(at: 2)))")
                }
            }
        }
        // Positive control: the scan sees every restore site: a backup or media in Settings, a backup on the Dashboard.
        // (The Mac's own setup screens, which had a fourth, are gone.) A new one is added here once it is checked.
        XCTAssertEqual(sites.sorted(), ["BackupSettingsView.swift:path", "BackupSettingsView.swift:path", "VaultBackupRestore.swift:path"])
        XCTAssertEqual(sites.filter { !$0.hasSuffix(":path") }, [], "a restore reads a copy, not the picked file")
    }
}
