import XCTest
@testable import MediaLogic

/// Copy to servers: a server that says "stored" and doesn't serve the file is
/// shown as failed, never as a copy. These run the app's own `copyStoredBlob`
/// against a server on this Mac.
final class CopyStoredCheckTests: XCTestCase {
    private let notThere = "The server said it stored this file, but it isn't there."
    private let notSent = "Not sent: this server said it stored other files, but they weren't there."
    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString)")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: file)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func hash(_ number: Int) -> String { String(format: "%064x", number) }

    private func check(pause: TimeInterval = 0.05, timeout: TimeInterval = 5) -> HostedFileCheck {
        HostedFileCheck(pauses: Array(repeating: pause, count: 4), timeout: timeout, applies: { _ in true })
    }

    private func copy(_ number: Int = 1, to servers: [StubMediaServer], run: BlobCopyRun = BlobCopyRun(),
                      check: HostedFileCheck? = nil) async -> [String: BlobCopyOutcome] {
        let blossom = BlossomService(configService: ConfigService.shared, nostrService: NostrService())
        return await blossom.copyStoredBlob(sha256: hash(number), fileURL: file, to: servers.map(\.base),
                                            batchAuth: "dGVzdA==", run: run, check: check ?? self.check())
    }

    func testOnlyTheServerThatLosesTheFileHasFailed() async throws {
        let loses = try await StubMediaServer { _, _ in .status(404) }
        let keeps = try await StubMediaServer { _, _ in .status(206) }
        defer { loses.stop(); keeps.stop() }
        let results = await copy(to: [loses, keeps])
        XCTAssertEqual(results, [loses.base: .failed(notThere), keeps.base: .copied])
        XCTAssertEqual(loses.uploads, 1, "not sent up again in the same try")
        XCTAssertEqual(keeps.asks.count, 1, "one ask when it's there")
    }

    func testAFileThatTurnsUpLateIsCopied() async throws {
        let server = try await StubMediaServer { ask, _ in .status(ask < 3 ? 404 : 200) }
        defer { server.stop() }
        let results = await copy(to: [server])
        XCTAssertEqual(results, [server.base: .copied])
    }

    func testNoTellingIsACopyAsBefore() async throws {
        for code in [401, 403, 429, 500, 503] {
            let server = try await StubMediaServer { _, _ in .status(code) }
            defer { server.stop() }
            let results = await copy(to: [server])
            XCTAssertEqual(results, [server.base: .copied], "\(code)")
        }
        let silent = try await StubMediaServer { _, _ in .silence }
        defer { silent.stop() }
        let results = await copy(to: [silent], check: check(timeout: 0.5))
        XCTAssertEqual(results, [silent.base: .copied])
    }

    func testHomeAndMeshServersAreNotAsked() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        let results = await copy(to: [server], check: HostedFileCheck())
        XCTAssertEqual(results, [server.base: .copied])
        XCTAssertTrue(server.asks.isEmpty)
    }

    /// Each loss costs an upload and 5 seconds, so a long copy stops sending
    /// to a server that keeps nothing.
    func testAServerThatKeepsNothingGetsTwoFilesARun() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        let run = BlobCopyRun()
        var results: [BlobCopyOutcome?] = []
        for number in 1...4 { results.append(await copy(number, to: [server], run: run)[server.base]) }
        XCTAssertEqual(results, [.failed(notThere), .failed(notThere), .failed(notSent), .failed(notSent)])
        XCTAssertEqual(server.uploads, 2)
        let again = await copy(3, to: [server])
        XCTAssertEqual(again, [server.base: .failed(notThere)], "Retry is a new run and asks again")
    }

    func testAServerThatServedAFileStaysInTheRun() async {
        let run = BlobCopyRun()
        await run.noteCheck("s", hash: "a", answer: .loads, seconds: 0)
        for hash in ["b", "c", "d"] { await run.noteCheck("s", hash: hash, answer: .missing, seconds: 5) }
        let refusal = await run.refusal("s")
        XCTAssertNil(refusal)
    }

    /// A check that hangs costs 10 seconds a file: after 20 the rest of the
    /// run goes on without asking that server.
    func testAServerThatNeverAnswersTheCheckStopsBeingAsked() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        let run = BlobCopyRun()
        await run.noteCheck(server.base, hash: "a", answer: .unknown, seconds: 10)
        let stillAsks = await run.asksAfterUpload(server.base)
        XCTAssertTrue(stillAsks)
        await run.noteCheck(server.base, hash: "b", answer: .unknown, seconds: 10)
        let results = await copy(to: [server], run: run)
        XCTAssertEqual(results, [server.base: .copied])
        XCTAssertTrue(server.asks.isEmpty)
    }

    func testStopDuringTheCheckLeavesTheFileWaiting() async throws {
        let server = try await StubMediaServer { _, _ in .status(404) }
        defer { server.stop() }
        let copying = Task { await copy(to: [server], check: check(pause: 30)) }
        for _ in 0..<200 where server.asks.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(server.asks.count, 1)
        copying.cancel()
        let results = await copying.value
        XCTAssertEqual(results, [server.base: .stopped])
    }
}
