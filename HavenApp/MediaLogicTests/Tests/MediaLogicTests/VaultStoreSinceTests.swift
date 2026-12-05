import XCTest
@testable import MediaLogic

/// V-A12: a Vault entry with nothing new asks the store `if_not` its last
/// version and takes no rows; anything that dropped the rows reads whole.
final class VaultStoreSinceTests: XCTestCase {
    private let filters: [[String: Any]] = [["kinds": [1], "authors": ["aa"], "limit": 400]]

    func testHeldVersionIsAskedOnlyWhileTheRowsAreHeld() {
        var since = VaultStoreSince()
        let key = VaultStoreSince.key(owner: "AA", generation: 3, filters: filters)
        XCTAssertNil(since.ifNot(key, holdingRows: true), "first read is whole")
        since.took(key, version: "v1")
        XCTAssertEqual(since.ifNot(key, holdingRows: true), "v1")
        XCTAssertNil(since.ifNot(key, holdingRows: false), "an empty screen reads whole")
        since.took(key, version: nil) // an older engine answers no version
        XCTAssertNil(since.ifNot(key, holdingRows: true))
        since.took(key, version: "v2")
        since.forget()
        XCTAssertNil(since.ifNot(key, holdingRows: true), "an account switch forgets")
    }

    func testAResetAnotherAccountOrOtherFiltersReadWhole() {
        var since = VaultStoreSince()
        let key = VaultStoreSince.key(owner: "aa", generation: 3, filters: filters)
        since.took(key, version: "v1")
        XCTAssertEqual(since.ifNot(VaultStoreSince.key(owner: "AA", generation: 3, filters: filters), holdingRows: true), "v1")
        XCTAssertNil(since.ifNot(VaultStoreSince.key(owner: "aa", generation: 4, filters: filters), holdingRows: true))
        XCTAssertNil(since.ifNot(VaultStoreSince.key(owner: "bb", generation: 3, filters: filters), holdingRows: true))
        let wider: [[String: Any]] = [["kinds": [1], "authors": ["aa", "cc"], "limit": 400]]
        XCTAssertNil(since.ifNot(VaultStoreSince.key(owner: "aa", generation: 3, filters: wider), holdingRows: true))
    }

    func testAnswerAndRequestShapes() throws {
        let unchanged = try XCTUnwrap(VaultStoreRead(Data(#"{"events":[],"version":"v1","unchanged":true}"#.utf8)))
        XCTAssertTrue(unchanged.unchanged); XCTAssertEqual(unchanged.version, "v1"); XCTAssertTrue(unchanged.rows.isEmpty)
        let whole = try XCTUnwrap(VaultStoreRead(Data(#"{"events":[{"id":"x"}],"version":"v2"}"#.utf8)))
        XCTAssertFalse(whole.unchanged); XCTAssertEqual(whole.rows.count, 1); XCTAssertEqual(whole.version, "v2")
        let old = try XCTUnwrap(VaultStoreRead(Data(#"{"events":[]}"#.utf8)))
        XCTAssertNil(old.version)
        XCTAssertNil(VaultStoreRead(Data(#"{"error":"not ready"}"#.utf8)))

        let plain = try XCTUnwrap(VaultStoreRead.request(filters: filters, ifNot: nil))
        XCTAssertFalse(plain.contains("if_not"))
        let asked = try XCTUnwrap(VaultStoreRead.request(filters: filters, ifNot: "v1"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(asked.utf8)) as? [String: Any])
        XCTAssertEqual(body["if_not"] as? String, "v1")
        XCTAssertNotNil(body["filters"])
    }
}
