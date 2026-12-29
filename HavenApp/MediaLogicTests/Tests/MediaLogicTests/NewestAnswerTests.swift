import XCTest
@testable import MediaLogic

/// Covers, clips, GIF searches and recipe lists: the newest pick is the one
/// that counts, and what is on screen is what goes out.
final class NewestAnswerTests: XCTestCase {
    func testTheOlderOfTwoPicksNeverWins() {
        var cover = LatestAsk()
        let first = cover.begin(), second = cover.begin()
        XCTAssertTrue(cover.isWaiting)
        XCTAssertTrue(cover.answered(second))
        XCTAssertFalse(cover.answered(first), "the older photo came in last")
        XCTAssertFalse(cover.isWaiting)
    }

    func testAnOlderAnswerDoesNotEndTheWait() {
        var cover = LatestAsk()
        let first = cover.begin(), second = cover.begin()
        XCTAssertFalse(cover.answered(first))
        XCTAssertTrue(cover.isWaiting, "Publish still waits for the second")
        XCTAssertTrue(cover.answered(second))
    }

    func testARemovedCoverDoesNotComeBack() {
        var cover = LatestAsk()
        let pick = cover.begin()
        cover.drop()
        XCTAssertFalse(cover.isWaiting)
        XCTAssertFalse(cover.answered(pick))
    }

    // MARK: GIFs

    private func gifs(_ ids: ClosedRange<Int>) -> [GifItem] {
        ids.map { GifItem(NostrBuildGif(id: "\($0)", url: URL(string: "https://example.com/\($0).gif")!, title: "",
                                        previewURL: URL(string: "https://example.com/\($0).webp")!, stillURL: nil,
                                        aspectRatio: 1)) }
    }

    func testAPageThatFailsKeepsTheGIFsAlreadyHere() {
        var results = GifSearchResults(query: "cat")
        results.add(gifs(1...4), number: 0, paging: true, step: 8)
        results.asking()
        results.failed("No connection")
        XCTAssertEqual(results.items.count, 4)
        XCTAssertEqual(results.revealed, 4)
        XCTAssertEqual(results.nextPage, 1, "the same page is asked for again")
        XCTAssertFalse(results.reachedEnd)
        results.asking()
        XCTAssertNil(results.errorMessage)
        results.add(gifs(4...6), number: 1, paging: true, step: 8)
        XCTAssertEqual(results.items.count, 6)
        XCTAssertEqual(results.revealed, 6)
        results.add(gifs(1...6), number: 2, paging: true, step: 8)
        XCTAssertTrue(results.reachedEnd)
    }

    func testMoreShowsWhatIsHereFirst() {
        var results = GifSearchResults(query: "cat")
        results.add(gifs(1...10), number: 0, paging: true, step: 8)
        XCTAssertEqual(results.revealed, 8)
        XCTAssertTrue(results.revealMore(8))
        XCTAssertEqual(results.revealed, 10)
        XCTAssertFalse(results.revealMore(8))
    }

    /// The picker is a view, so its wiring is read from the source.
    func testThePickerHidesTheGridOnlyWhenThereIsNoneAndPagesItsOwnSearch() throws {
        let picker = try source("Views/GifPickerSheet.swift")
        XCTAssertTrue(picker.contains("if let errorMessage = state.errorMessage, state.items.isEmpty {"))
        XCTAssertTrue(picker.contains("let text = states[requested]?.query ?? trimmedQuery"))
    }

    // MARK: Recipes

    func testAmountsKeepTheirDecimals() {
        XCTAssertEqual(RecipeLines.parse("1.5 cups flour\n- 2.25 tsp salt\n0.5 l milk"),
                       ["1.5 cups flour", "2.25 tsp salt", "0.5 l milk"])
    }

    func testBulletsAndNumbersStillGo() {
        XCTAssertEqual(RecipeLines.parse("1. Preheat\n2) Mix\n3.Bake\n\n• 2 eggs\n* Rest\r\n10. Serve"),
                       ["Preheat", "Mix", "Bake", "2 eggs", "Rest", "Serve"])
        XCTAssertEqual(RecipeLines.parse("1. 1.5 cups flour"), ["1.5 cups flour"])
    }

    // MARK: Publish waits

    func testPublishWaitsForThePhoto() throws {
        for file in ["Views/Audio/Publish/NewSongView.swift", "Views/Audio/Publish/AlbumPublishForm.swift",
                     "Views/Podcasts/Publish/PodcastNewEpisodeView.swift"] {
            XCTAssertTrue(try source(file).contains(".disabled(problem != nil || busy || coverUploading)"), file)
        }
        XCTAssertTrue(try source("Views/Podcasts/Publish/PodcastShowEditorView.swift").contains(".disabled(coverUploading || "))
        XCTAssertTrue(try source("Views/LongFormComposeView.swift").contains("isPosting || coverLoad.isWaiting)"))
        XCTAssertTrue(try source("Views/MarketplaceSellView.swift").contains("isPosting || readingPhotos > 0)"))
    }

    /// A clip that can't be used must not leave the one before it to be posted.
    func testReplacingAClipDropsTheOldOneFirst() throws {
        let view = try source("Views/DivineComposeView.swift")
        let start = try XCTUnwrap(view.range(of: "private func prepare("))
        let body = view[start.upperBound...]
        let dropped = try XCTUnwrap(body.range(of: "clip = nil"))
        let made = try XCTUnwrap(body.range(of: "PreparedClip.make("))
        XCTAssertLessThan(dropped.lowerBound, made.lowerBound)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
