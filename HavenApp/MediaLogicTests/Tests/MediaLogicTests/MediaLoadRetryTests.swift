import XCTest
@testable import MediaLogic

final class MediaLoadRetryTests: XCTestCase {
    func testFirstFailureRetriesItselfThenWaitsForATap() {
        XCTAssertFalse(MediaLoadRetry.retriesItself(afterFailures: 0))
        XCTAssertTrue(MediaLoadRetry.retriesItself(afterFailures: 1))
        XCTAssertFalse(MediaLoadRetry.retriesItself(afterFailures: 2))
        XCTAssertFalse(MediaLoadRetry.retriesItself(afterFailures: 9))
    }

    func testDownloadGivesUpWellBeforeTheSystemsMinute() {
        XCTAssertEqual(MediaLoadRetry.downloadTimeout, 20)
    }

    func testProbeKeepsATypeTheServerNamed() {
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 206, contentType: "Video/MP4; codecs=avc1"), .type("video/mp4"))
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 200, contentType: "image/jpeg"), .type("image/jpeg"))
    }

    func testProbeAnsweredWithNoTypeIsNotAskedAgain() {
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 200, contentType: nil), .noType)
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 206, contentType: " ; charset=x"), .noType)
    }

    func testProbeThatFailedIsWorthAskingAgain() {
        // No answer at all, and an error status: neither says what the link is.
        XCTAssertEqual(MediaLoadRetry.probeResult(status: nil, contentType: nil), .failed)
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 404, contentType: "text/html"), .failed)
        XCTAssertEqual(MediaLoadRetry.probeResult(status: 503, contentType: "image/jpeg"), .failed)
    }

    func testProbeStopsAfterItsAttempts() {
        XCTAssertTrue(MediaLoadRetry.probesAgain(afterFailures: 0))
        XCTAssertTrue(MediaLoadRetry.probesAgain(afterFailures: 2))
        XCTAssertFalse(MediaLoadRetry.probesAgain(afterFailures: 3))
    }
}
