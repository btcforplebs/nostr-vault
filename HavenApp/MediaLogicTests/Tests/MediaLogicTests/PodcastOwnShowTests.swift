import XCTest
@testable import MediaLogic

/// F4-FIX 4: "1 episode", and your own show plays from New episodes (and so
/// from search) and from its manage page.
final class PodcastOwnShowTests: XCTestCase {
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("HavenApp")

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.app.appendingPathComponent(path), encoding: .utf8)
    }

    func testEpisodeCountIsSingularForOne() {
        XCTAssertEqual(PodcastCountText.episodes(0), "0 episodes")
        XCTAssertEqual(PodcastCountText.episodes(1), "1 episode")
        XCTAssertEqual(PodcastCountText.episodes(2), "2 episodes")
    }

    func testNoTileOrPageBuildsItsOwnEpisodeCount() throws {
        for path in ["Views/Podcasts/PodcastAddFeedView.swift", "Views/Podcasts/PodcastMyShowsSection.swift",
                     "Views/Podcasts/Publish/PodcastPublishedShowsSection.swift",
                     "Views/Podcasts/Publish/PodcastManageShowPage.swift"] {
            let text = try source(path)
            XCTAssertFalse(text.contains("count) episodes\""), path)
            XCTAssertFalse(text.contains("?? 0) episodes\""), path)
            XCTAssertTrue(text.contains("PodcastCountText.episodes("), path)
        }
    }

    func testOwnShowsFeedNewEpisodesAndStayInSearch() throws {
        let newEpisodes = try source("Views/Podcasts/PodcastNewEpisodesSection.swift")
        XCTAssertTrue(newEpisodes.contains("for key in own.keys"))
        let published = try source("Views/Podcasts/Publish/PodcastPublishedShowsSection.swift")
        XCTAssertFalse(published.contains("if tabs.query.isEmpty {\n            VStack"), "hidden while searching")
        XCTAssertTrue(published.contains("tabs.query.isEmpty || !matching.isEmpty"))
    }

    func testManagePageEpisodesHaveAPlayButton() throws {
        let page = try source("Views/Podcasts/Publish/PodcastManageShowPage.swift")
        XCTAssertTrue(page.contains("PodcastEpisodeRow(episode: episode)"))
        XCTAssertTrue(page.contains("PodcastEpisodeRef(nostr: $0, show: s)"))
    }
}
