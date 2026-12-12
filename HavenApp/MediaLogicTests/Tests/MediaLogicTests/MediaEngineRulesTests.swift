import XCTest
@testable import MediaLogic

/// NV 3.5 media engine (E3): sizes kept, retries, which links it fetches.
final class MediaEngineRulesTests: XCTestCase {
    func testBuckets() {
        // Pixels: points times the screen scale.
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 80, scale: 3), 240)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 120, scale: 3), 480)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 120, scale: 2), 240)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 390, scale: 3), 1280)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 800, scale: 3), 2048)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 0, scale: 3), 2048)
        XCTAssertEqual(MediaEngineRules.bucket(forPoints: 300, scale: 0), 480)
        XCTAssertEqual(MediaEngineRules.servingBuckets(for: 960), [960, 1280, 2048])
    }

    func testRetriesTwoEightThirtyThenATap() {
        XCTAssertNil(MediaEngineRules.retryDelay(afterFailures: 0))
        XCTAssertEqual(MediaEngineRules.retryDelay(afterFailures: 1), 2)
        XCTAssertEqual(MediaEngineRules.retryDelay(afterFailures: 2), 8)
        XCTAssertEqual(MediaEngineRules.retryDelay(afterFailures: 3), 30)
        XCTAssertNil(MediaEngineRules.retryDelay(afterFailures: 4))
    }

    func testOnlyPassingFailuresRetry() {
        XCTAssertTrue(MediaEngineRules.isTransient(status: 503, urlErrorCode: nil))
        XCTAssertTrue(MediaEngineRules.isTransient(status: 429, urlErrorCode: nil))
        XCTAssertFalse(MediaEngineRules.isTransient(status: 404, urlErrorCode: nil))
        XCTAssertFalse(MediaEngineRules.isTransient(status: 403, urlErrorCode: nil))
        XCTAssertTrue(MediaEngineRules.isTransient(status: nil, urlErrorCode: NSURLErrorTimedOut))
        XCTAssertTrue(MediaEngineRules.isTransient(status: nil, urlErrorCode: NSURLErrorNetworkConnectionLost))
        XCTAssertFalse(MediaEngineRules.isTransient(status: nil, urlErrorCode: NSURLErrorCancelled))
        XCTAssertFalse(MediaEngineRules.isTransient(status: nil, urlErrorCode: nil))
    }

    func testFetchesPlainWebLinksOnly() {
        let web = URL(string: "https://h.example/a.jpg")!
        XCTAssertTrue(MediaEngineRules.fetchesItself(web, isLocal: false, isMeshOnly: false))
        XCTAssertFalse(MediaEngineRules.fetchesItself(web, isLocal: true, isMeshOnly: false))
        XCTAssertFalse(MediaEngineRules.fetchesItself(web, isLocal: false, isMeshOnly: true))
        XCTAssertFalse(MediaEngineRules.fetchesItself(URL(string: "blossom:abc")!, isLocal: false, isMeshOnly: false))
        XCTAssertFalse(MediaEngineRules.fetchesItself(URL(fileURLWithPath: "/tmp/a.jpg"), isLocal: false, isMeshOnly: false))
    }

    func testOneKeyPerFile() {
        let x = String(repeating: "a", count: 64)
        let a = URL(string: "https://one.example/\(x).jpg")!, b = URL(string: "https://two.example/\(x).jpg")!
        XCTAssertEqual(MediaEngineRules.storeKey(url: a, sha256: x), MediaEngineRules.storeKey(url: b, sha256: x.uppercased()))
        XCTAssertNotEqual(MediaEngineRules.storeKey(url: a, sha256: nil), MediaEngineRules.storeKey(url: b, sha256: nil))
    }
}
