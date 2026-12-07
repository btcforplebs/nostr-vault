import XCTest
@testable import MediaLogic

/// Small JSON answers (NIP-11, voice-room passes) are read up to 64 KB.
final class CappedBodyTests: XCTestCase {
    private func stream(_ count: Int) -> AsyncStream<UInt8> {
        AsyncStream { c in
            for _ in 0..<count { c.yield(0x61) }
            c.finish()
        }
    }

    func testKeepsAnAnswerUpToTheCap() async throws {
        let data = try await CappedBody.collect(stream(CappedBody.smallJSON), max: CappedBody.smallJSON)
        XCTAssertEqual(data?.count, 64 * 1024)
    }

    func testStopsPastTheCap() async throws {
        let data = try await CappedBody.collect(stream(CappedBody.smallJSON + 1), max: CappedBody.smallJSON)
        XCTAssertNil(data)
    }

    func testStopsAnEndlessStreamWithoutReadingItAll() async throws {
        let endless = AsyncStream<UInt8> { c in
            Task { while !Task.isCancelled { c.yield(0x20); await Task.yield() } }
        }
        let data = try await CappedBody.collect(endless, max: 1024)
        XCTAssertNil(data)
    }

    func testWholeRequestDeadline() {
        let session = CappedBody.session(seconds: 8)
        XCTAssertEqual(session.configuration.timeoutIntervalForResource, 8)
        session.invalidateAndCancel()
    }
}
