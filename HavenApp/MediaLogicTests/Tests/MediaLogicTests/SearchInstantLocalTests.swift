import XCTest
@testable import MediaLogic

/// The instant pass matches the in-memory profile cache and feed notes the
/// way Global search does (every term, any field), and the streamed answer
/// merges over it without losing either side.
final class SearchInstantLocalTests: XCTestCase {
    private struct P { let name: String?; let about: String? }
    private struct N { let id: String; let content: String; let tags: [[String]]; let at: Date }

    private func run(_ q: String, profiles: [String: P], notes: [N] = [],
                     cancelled: @escaping () -> Bool = { false }) -> (profiles: [P], notes: [N]) {
        SearchInstantLocal.match(matcher: SearchTermMatcher(query: q)!, profiles: profiles, notes: notes,
                                 profileFields: { [$0.name, $0.about] },
                                 noteContent: \.content, noteTags: \.tags, createdAt: \.at,
                                 isCancelled: cancelled)
    }

    func testProfilesMatchEveryTermAcrossFieldsAndPubkey() {
        let profiles = ["k1": P(name: "Jane", about: "builds relays"),
                        "k2": P(name: "John", about: "relays"),
                        "abcdef": P(name: "Nobody", about: nil)]
        XCTAssertEqual(run("jane relay", profiles: profiles).profiles.map(\.name), ["Jane"])
        XCTAssertEqual(run("RELAYS", profiles: profiles).profiles.map(\.name), ["Jane", "John"])
        XCTAssertEqual(run("bcde", profiles: profiles).profiles.map(\.name), ["Nobody"])
    }

    func testNotesNewestFirstAndTitleTagsCount() {
        let old = N(id: "1", content: "bitcoin fixes this", tags: [], at: Date(timeIntervalSince1970: 1))
        let new = N(id: "2", content: "long read", tags: [["title", "Bitcoin notes"]], at: Date(timeIntervalSince1970: 2))
        let miss = N(id: "3", content: "coffee", tags: [], at: Date(timeIntervalSince1970: 3))
        XCTAssertEqual(run("bitcoin", profiles: [:], notes: [old, new, miss]).notes.map(\.id), ["2", "1"])
    }

    func testNotesCappedAtMax() {
        let notes = (0..<(SearchInstantLocal.maxNotes + 50)).map {
            N(id: "\($0)", content: "nostr", tags: [], at: Date(timeIntervalSince1970: TimeInterval($0)))
        }
        let out = run("nostr", profiles: [:], notes: notes).notes
        XCTAssertEqual(out.count, SearchInstantLocal.maxNotes)
        XCTAssertEqual(out.first?.id, "\(SearchInstantLocal.maxNotes + 49)")
    }

    func testCancelledPassReturnsNothing() {
        var profiles: [String: P] = [:]
        for i in 0..<2000 { profiles["k\(i)"] = P(name: "sam\(i)", about: nil) }
        XCTAssertTrue(run("sam", profiles: profiles, cancelled: { true }).profiles.isEmpty)
    }

    func testUnionKeepsStreamFirstAndAddsOnlyMissing() {
        let out = SearchInstantLocal.union(["a", "b"], ["b", "c", "a", "d"], key: { $0 })
        XCTAssertEqual(out, ["a", "b", "c", "d"])
        XCTAssertEqual(SearchInstantLocal.union([String](), ["x"], key: { $0 }), ["x"])
        XCTAssertEqual(SearchInstantLocal.union(["x"], [], key: { $0 }), ["x"])
    }
}
