import XCTest
@testable import MediaLogic

/// `ProfileFeedLoader.applyFloor`: a late relay with a newer cursor raised
/// the floor and pulled posts already on screen back into the held list,
/// so the list shrank until it healed (Tron, #3497).
final class ProfileFloorMoveTests: XCTestCase {
    private typealias Post = (id: String, at: Int64)
    private let at: (Post) -> Int64 = { $0.at }
    private let newestFirst: (Post, Post) -> Bool = { $0.at != $1.at ? $0.at > $1.at : $0.id > $1.id }

    /// A full page of `limit` posts from `relay`, oldest at `oldest`.
    private func fullPage(_ cursors: inout ProfilePagingCursors, _ relay: String, oldest: Int64) {
        cursors.beginRound(relay)
        for i in 0..<cursors.limit { cursors.received(relay, at: oldest + Int64(i)) }
        cursors.answered(relay, finished: true)
    }

    func testLateRelayWithNewerCursorKeepsShownPosts() {
        var cursors = ProfilePagingCursors(limit: 3)
        fullPage(&cursors, "wss://fast", oldest: 100)
        XCTAssertEqual(cursors.floor, 100)
        let shown: [Post] = [("a", 300), ("b", 250), ("c", 200), ("d", 150), ("e", 100)]
        let held: [Post] = [("f", 90)]

        // The slow relay answers late: its cursor is newer, so the floor rises.
        fullPage(&cursors, "wss://slow", oldest: 220)
        XCTAssertEqual(cursors.floor, 220)

        let moved = ProfileFloorMove.apply(shown: shown, held: held, cursors: cursors, createdAt: at, by: newestFirst)
        XCTAssertNil(moved, "nothing waiting passed the floor, so nothing moves")
        // What applyFloor shows afterwards: unchanged, never fewer.
        XCTAssertEqual((moved?.shown ?? shown).count, shown.count)
    }

    func testWaitingPostsComeOnWhenTheFloorDrops() {
        var cursors = ProfilePagingCursors(limit: 3)
        fullPage(&cursors, "wss://slow", oldest: 220)
        let shown: [Post] = [("a", 300), ("b", 250)]
        let held: [Post] = [("c", 200), ("d", 150), ("e", 90)]

        // The slow relay pages down to 100.
        fullPage(&cursors, "wss://slow", oldest: 100)
        let moved = ProfileFloorMove.apply(shown: shown, held: held, cursors: cursors, createdAt: at, by: newestFirst)
        XCTAssertEqual(moved?.shown.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(moved?.held.map(\.id), ["e"])
    }

    func testShownPostsBelowARaisedFloorStayWhileWaitingOnesComeOn() {
        var cursors = ProfilePagingCursors(limit: 3)
        fullPage(&cursors, "wss://fast", oldest: 220)
        // Shown before the floor rose to 220; one waiting post is above it.
        let shown: [Post] = [("a", 300), ("c", 150)]
        let held: [Post] = [("b", 250), ("d", 90)]
        let moved = ProfileFloorMove.apply(shown: shown, held: held, cursors: cursors, createdAt: at, by: newestFirst)
        XCTAssertEqual(moved?.shown.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(moved?.held.map(\.id), ["d"])
    }
}
