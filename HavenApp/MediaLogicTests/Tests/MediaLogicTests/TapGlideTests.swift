import XCTest
@testable import MediaLogic

/// A tapped post goes straight to its place, and so do the posts under it.
final class TapGlideTests: XCTestCase {
    private let steps = stride(from: 0, through: 1.0, by: 0.05)

    /// The post under it is drawn at the line's top plus its growing height.
    func testThePostUnderAnOpeningOneOnlyMovesOneWay() {
        for (from, to, line, post) in [(377.0, 72.0, 90.0, 440.0), (690, 72, 90, 120), (-65, 72, 90, 400), (180, 72, 90, 180)] {
            let next = steps.map { step in
                var glide = TapGlide(lineId: "a", from: from, to: to, lineTop: 1500)
                glide.progress = step
                return glide.contentTop + glide.lineTop + line + (post - line) * step
            }
            let turns = Set(zip(next, next.dropFirst()).map { $1 >= $0 })
            XCTAssertEqual(turns.count, 1, "from \(from): \(next)")
            XCTAssertEqual(next.last ?? 0, to + post, accuracy: 0.001)
        }
    }

    /// A post that closes above moves the line in the list; on screen the
    /// line keeps to its way.
    func testAClosingPostAboveDoesNotPushIt() {
        var glide = TapGlide(lineId: "a", from: 477, to: 72, lineTop: 2000)
        XCTAssertEqual(glide.contentTop + 2000, 477)
        for step in steps {
            glide.progress = step
            glide.lineTop = 2000 - 350 * step
            XCTAssertEqual(glide.contentTop + glide.lineTop, 477 - 405 * step, accuracy: 0.001)
        }
    }
}
