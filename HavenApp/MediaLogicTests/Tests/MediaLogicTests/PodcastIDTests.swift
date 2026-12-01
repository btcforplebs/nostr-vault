import XCTest
@testable import MediaLogic

final class PodcastIDTests: XCTestCase {
    /// The two pairs the podcast namespace's guid.md gives.
    func testFeedGUIDMatchesTheSpecExamples() {
        XCTAssertEqual(PodcastID.feedGUID(forFeedURL: "mp3s.nashownotes.com/pc20rss.xml"),
                       "917393e3-1b1e-5cef-ace4-edaa54e1f810")
        XCTAssertEqual(PodcastID.feedGUID(forFeedURL: "podnews.net/rss"),
                       "9b024349-ccf0-5f69-a609-6b82873eab3c")
    }

    func testFeedGUIDStripsSchemeAndTrailingSlashes() {
        let g = "9b024349-ccf0-5f69-a609-6b82873eab3c"
        XCTAssertEqual(PodcastID.feedGUID(forFeedURL: "https://podnews.net/rss"), g)
        XCTAssertEqual(PodcastID.feedGUID(forFeedURL: "http://podnews.net/rss//"), g)
        XCTAssertEqual(PodcastID.feedGUID(forFeedURL: " https://podnews.net/rss/ \n"), g)
    }

    func testTagsAndRootTags() {
        let ep = PodcastID.episode("https://bowlafterbowl.com/episodes/episode-468/")
        XCTAssertEqual(ep.tags(hint: "https://fountain.fm/episode/x"), [
            ["i", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/", "https://fountain.fm/episode/x"],
            ["k", "podcast:item:guid"],
        ])
        XCTAssertEqual(ep.rootTags(), [
            ["I", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/"],
            ["K", "podcast:item:guid"],
        ])
        XCTAssertEqual(PodcastID.show("abc").tags(), [["i", "podcast:guid:abc"], ["k", "podcast:guid"]])
        XCTAssertEqual(PodcastID.publisher("p").kind, "podcast:publisher:guid")
    }

    func testParsesEachPrefixAndRejectsEmptyOrForeign() {
        XCTAssertEqual(PodcastID(value: "podcast:guid:abc"), .show("abc"))
        XCTAssertEqual(PodcastID(value: "podcast:item:guid:abc"), .episode("abc"))
        XCTAssertEqual(PodcastID(value: "podcast:publisher:guid:abc"), .publisher("abc"))
        XCTAssertNil(PodcastID(value: "podcast:item:guid:"))
        XCTAssertNil(PodcastID(value: "isbn:9780765382030"))
        // Exact compare: case and slashes are part of the GUID.
        XCTAssertNotEqual(PodcastID(value: "podcast:item:guid:ABC"), PodcastID(value: "podcast:item:guid:abc"))
    }

    /// A Fountain kind-1 note: episode + show `i` tags, a repeat, junk.
    func testAllInTagsKeepsOrderHintsAndDropsRepeats() {
        let tags = [
            ["i", "podcast:item:guid:e1", "https://fountain.fm/episode/E"],
            ["k", "podcast:item:guid"],
            ["i", "podcast:guid:s1", ""],
            ["i", "podcast:item:guid:e1"],
            ["I", "podcast:item:guid:root"],
            ["i"],
            ["i", "https://example.com"],
        ]
        let all = PodcastID.all(inTags: tags)
        XCTAssertEqual(all.map(\.id), [.episode("e1"), .show("s1")])
        XCTAssertEqual(all.map(\.hint), ["https://fountain.fm/episode/E", nil])
    }
}
