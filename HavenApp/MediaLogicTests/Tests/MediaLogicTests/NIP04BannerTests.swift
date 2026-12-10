import XCTest
@testable import MediaLogic

final class NIP04BannerTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "NIP04BannerTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testShowsOnlyWithNIP04MessagesUntilClosed() {
        XCTAssertTrue(NIP04Banner.shows(hasNIP04Messages: true, dismissed: false))
        XCTAssertFalse(NIP04Banner.shows(hasNIP04Messages: true, dismissed: true))
        XCTAssertFalse(NIP04Banner.shows(hasNIP04Messages: false, dismissed: false))
    }

    func testClosingIsRememberedOnThisDevice() {
        XCTAssertFalse(NIP04Banner.isDismissed(in: defaults))
        NIP04Banner.dismiss(in: defaults)
        XCTAssertTrue(NIP04Banner.isDismissed(in: defaults))
        // Same key the view's @AppStorage reads, so every conversation sees it.
        XCTAssertTrue(defaults.bool(forKey: NIP04Banner.storageKey))
    }
}
