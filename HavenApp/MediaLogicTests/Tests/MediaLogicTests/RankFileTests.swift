import XCTest
@testable import MediaLogic

/// "Save ranking for the web": only the active account's file, only when it
/// checks out, unchanged.
final class RankFileTests: XCTestCase {
    private let me = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
    private var dir: URL!, temp: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        dir = root.appendingPathComponent("db")
        temp = root.appendingPathComponent("tmp")
        for d in [dir!, temp!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    private func ranking(_ account: String) -> String {
        #"{"version":2, "account":"\#(account)","builtAt":1798000000,"maxHop":3,"floor":45,"unknown":[1],"people":[["\#(other)",88.5,1]]}"#
    }

    private func put(_ text: String, for account: String) throws {
        try Data(text.utf8).write(to: dir.appendingPathComponent(TrustRankCopy.fileName(account: account)))
    }

    private var left: [String] { (try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? [] }

    func testTheSavedFileIsTheSameBytesAndNamesNoAccount() throws {
        try put(ranking(me), for: me)
        let file = try XCTUnwrap(RankFile.prepare(account: me, in: dir, temp: temp))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), ranking(me))
        XCTAssertFalse(file.lastPathComponent.contains(me))
        XCTAssertEqual(file.pathExtension, "json", "the web app's picker takes .json")
        XCTAssertNotNil(TempFileSweep.kind(of: file.deletingLastPathComponent().lastPathComponent), "a killed app's copy is cleared later")
        XCTAssertEqual(TempFileSweep.sweep(directory: temp).removed, 0, "not while it may be in use")
        XCTAssertEqual(TempFileSweep.sweep(directory: temp, now: Date().addingTimeInterval(2 * 86_400)).removed, 1)
        XCTAssertEqual(left, [])
        RankFile.discard(try XCTUnwrap(RankFile.prepare(account: me, in: dir, temp: temp)))
        XCTAssertEqual(left, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(TrustRankCopy.fileName(account: me)).path),
                      "the Vault's own file stays")
    }

    func testNothingIsSavedForAnotherAccountOrABrokenFile() throws {
        XCTAssertNil(RankFile.prepare(account: me, in: dir, temp: temp), "no ranking")
        try put(ranking(other), for: other)
        XCTAssertNil(RankFile.prepare(account: me, in: dir, temp: temp), "only another account has one")
        for bad in [ranking(other), String(ranking(me).dropLast(5)), ranking(me).replacingOccurrences(of: "88.5", with: "188.5"), ""] {
            try put(bad, for: me)
            XCTAssertNil(RankFile.prepare(account: me, in: dir, temp: temp))
        }
        XCTAssertNil(RankFile.prepare(account: "", in: dir, temp: temp))
        XCTAssertEqual(left, [])
    }

    func testTheNameHasTheDayItWasRanked() throws {
        XCTAssertEqual(RankFile.name(builtAt: 1_798_000_000, zone: try XCTUnwrap(TimeZone(identifier: "UTC"))), "Nostr Vault ranking 2026-12-23.json")
    }

    func testTheRowSaysToKeepItPrivateAndBothScreensShowIt() throws {
        let row = try AppSource.read("Views/TrustWeb/SaveRankingRow.swift")
        XCTAssertTrue(row.contains("Keep it private"))
        XCTAssertTrue(row.contains("guard me == configService.activeAccountHexPubkey else { return RankFile.discard(file) }"))
        for screen in ["Views/TrustWeb/MyWebDesktopVaultSection.swift", "Views/VaultStatus/MacVaultStatusCard.swift"] {
            XCTAssertTrue(try AppSource.read(screen).contains("SaveRankingRow()"), screen)
        }
    }
}
