import XCTest
@testable import MediaLogic

/// Settings › Appearance › Posts (PostStyle): the saved key and values are
/// shared with web and Android, so they must not drift.
final class PostStyleTests: XCTestCase {
    func testKeyAndValuesMatchTheOtherApps() {
        XCTAssertEqual(PostStyle.storageKey, "postStyle")
        XCTAssertEqual(PostStyle.carded.rawValue, "carded")
        XCTAssertEqual(PostStyle.uncarded.rawValue, "uncarded")
    }

    func testNothingSavedOrUnknownIsCarded() {
        XCTAssertEqual(PostStyle(setting: ""), .carded)
        XCTAssertEqual(PostStyle(setting: "flat"), .carded)
        XCTAssertEqual(PostStyle(setting: "uncarded"), .uncarded)
    }

    func testPickerWordsNeverSayTheme() {
        XCTAssertEqual(PostStyle.allCases.map(\.title), ["Carded", "Uncarded"])
    }
}
