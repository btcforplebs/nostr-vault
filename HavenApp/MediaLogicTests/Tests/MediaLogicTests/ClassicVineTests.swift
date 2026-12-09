import XCTest
@testable import MediaLogic

/// Classic diVines: archived original Vines on relay.divine.video. Tags below
/// are from a real archive event (2026-12-09, created_at 1507330907).
final class ClassicVineTests: XCTestCase {
    private let archiveTags: [[String]] = [
        ["d", "user-archive-IMG_0342"],
        ["imeta", "url https://media.divine.video/83041c1e", "m video/mp4"],
        ["title", "Vine by ActorWarren"],
        ["author", "ActorWarren"],
        ["platform", "vine"],
        ["L", "archive.divine.video"],
        ["l", "vine-archive", "archive.divine.video"],
        ["l", "user-submitted", "archive.divine.video"],
    ]

    func testRealArchiveEventParses() throws {
        let vine = try XCTUnwrap(ClassicVine(tags: archiveTags, createdAt: 1_507_330_907))
        XCTAssertEqual(vine.title, "Vine by ActorWarren")
        XCTAssertEqual(vine.author, "ActorWarren")
        XCTAssertNil(vine.loops)
        XCTAssertEqual(vine.year, 2017)
        XCTAssertEqual(vine.byline, "ActorWarren · 2017")
    }

    func testLoopsVineIdAndVineLink() throws {
        let tags = [
            ["l", "vine-archive", "archive.divine.video"],
            ["author", "  KingBach "], ["loops", "45,123,456"], ["vine_id", "OBzXq3Kb5Oi"],
            ["r", "https://example.com/other"], ["r", "https://vine.co/v/OBzXq3Kb5Oi"],
        ]
        // 2014-06-01 UTC
        let vine = try XCTUnwrap(ClassicVine(tags: tags, createdAt: 1_401_580_800))
        XCTAssertEqual(vine.author, "KingBach")
        XCTAssertEqual(vine.loops, 45_123_456)
        XCTAssertEqual(vine.vineId, "OBzXq3Kb5Oi")
        XCTAssertEqual(vine.vineURL?.absoluteString, "https://vine.co/v/OBzXq3Kb5Oi")
        XCTAssertNil(vine.title)
        XCTAssertEqual(vine.byline, "KingBach · 45.1M loops · 2014")
    }

    func testEitherMarkerCountsAndNewDiVinesDoNot() {
        XCTAssertTrue(ClassicVine.isClassic(tags: [["platform", "vine"]]))
        XCTAssertTrue(ClassicVine.isClassic(tags: [["l", "vine-archive"]]))
        // A fresh diVine (seen on the relay with a content-warning `l`).
        XCTAssertFalse(ClassicVine.isClassic(tags: [["l", "tobacco", "content-warning"], ["title", "new"]]))
        XCTAssertNil(ClassicVine(tags: [["title", "new"]], createdAt: 1_796_816_730))
    }

    /// Phone uploads sent to the archive are vines too, but not on Classic.
    func testUserSubmittedUploadsStayOffTheClassicPage() {
        XCTAssertTrue(ClassicVine.isClassic(tags: archiveTags))
        XCTAssertFalse(ClassicVine.belongsOnClassicPage(tags: archiveTags))
        let realVine = [["l", "vine-archive", "archive.divine.video"], ["platform", "vine"], ["loops", "54"], ["vine_id", "abc"]]
        XCTAssertTrue(ClassicVine.belongsOnClassicPage(tags: realVine))
        XCTAssertFalse(ClassicVine.belongsOnClassicPage(tags: [["title", "new diVine"]]))
    }

    func testYearIsUTC() throws {
        // 2014-12-31 23:30 UTC is already 2015 east of UTC; the year stays 2014.
        let vine = try XCTUnwrap(ClassicVine(tags: [["platform", "vine"]], createdAt: 1_420_068_600))
        XCTAssertEqual(vine.year, 2014)
    }

    func testLoopsText() {
        XCTAssertEqual(ClassicVine.loopsText(1), "1 loop")
        XCTAssertEqual(ClassicVine.loopsText(9_999), "9999 loops")
        XCTAssertEqual(ClassicVine.loopsText(12_345), "12.3K loops")
        XCTAssertEqual(ClassicVine.loopsText(2_000_000), "2M loops")
        XCTAssertEqual(ClassicVine.loopsText(1_234_567_890), "1.2B loops")
        XCTAssertEqual(ClassicVine.loopsText(150_400), "150K loops")
    }

    func testCaptionThatRepeatsTheTitleIsDropped() throws {
        let vine = try XCTUnwrap(ClassicVine(
            tags: [["platform", "vine"], ["title", "Reliving Vine ReUp Party.  The time I saw Corduroy Cat naked. #ripvine"]],
            createdAt: 1_500_000_000
        ))
        XCTAssertTrue(vine.repeatsTitle("Reliving Vine ReUp Party.  The time I saw Corduroy Cat naked. #ripvine"))
        XCTAssertTrue(vine.repeatsTitle("Reliving Vine ReUp Party.  The time I saw…"))
        XCTAssertTrue(vine.repeatsTitle("Reliving Vine ReUp Party.  The time I saw Corduroy Cat naked. #ripvine #cats"))
        XCTAssertFalse(vine.repeatsTitle("Something else entirely"))
        let untitled = try XCTUnwrap(ClassicVine(tags: [["platform", "vine"]], createdAt: 1_500_000_000))
        XCTAssertFalse(untitled.repeatsTitle("Any caption"))
    }

    /// The relay hangs on `#l` and answers new diVines to a bare `search`, so
    /// every Classic REQ is capped at 2018 and never carries `#l`.
    func testFilterNeverSendsLabelAndCapsUntil() {
        let browse = ClassicVine.filter(search: nil, until: nil)
        XCTAssertEqual(browse["kinds"] as? [Int], [34236])
        XCTAssertEqual(browse["until"] as? Int64, ClassicVine.archiveEnd)
        XCTAssertNil(browse["#l"])
        XCTAssertNil(browse["search"])

        let later = ClassicVine.filter(search: "  ", until: 1_800_000_000)
        XCTAssertEqual(later["until"] as? Int64, ClassicVine.archiveEnd)
        XCTAssertNil(later["search"])

        let page = ClassicVine.filter(search: " cat ", until: 1_400_000_000, limit: 50)
        XCTAssertEqual(page["until"] as? Int64, 1_400_000_000)
        XCTAssertEqual(page["search"] as? String, "cat")
        XCTAssertEqual(page["limit"] as? Int, 50)
        XCTAssertNil(page["#l"])
    }
}
