import XCTest
@testable import MediaLogic

/// The Music feed shows as "Audio" (Audio plan B1) but keeps its stored raw
/// value, so feed choices, menu order and layouts saved as "Music" still load.
final class AudioFeedNameTests: XCTestCase {
    func testMusicFeedShowsAsAudio() {
        XCTAssertEqual(FeedMode.music.displayName, "Audio")
    }

    func testSavedMusicChoiceStillLoads() {
        XCTAssertEqual(FeedMode.music.rawValue, "Music")
        XCTAssertEqual(FeedMode(rawValue: "Music"), .music)
        XCTAssertEqual(FeedMenuEntry.menuOrder("Music,Following").first, .feed(.music))
    }
}
