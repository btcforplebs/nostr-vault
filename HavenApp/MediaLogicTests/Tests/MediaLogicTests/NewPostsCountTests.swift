import XCTest
@testable import MediaLogic

/// The New Posts pill's number is what a tap adds to the feed and view being
/// read (Logen 2026-12-29). Each case does the tap for real, with the feed's
/// own filter, grouping and By person rows, and compares.
final class NewPostsCountTests: XCTestCase {
    private let me = String(repeating: "0", count: 64)
    private let ann = String(repeating: "1", count: 64)
    private let bob = String(repeating: "2", count: 64)
    private let network = String(repeating: "3", count: 64)
    private let stranger = String(repeating: "4", count: 64)
    private let distant = String(repeating: "5", count: 64)
    private var follows: [String] { [ann, bob] }

    private enum Layout: CaseIterable { case flat, threaded, people, person }

    private var gate: WebGate.Web {
        WebGate.Web(own: [me], web: [ann, bob, network], loose: [distant],
                    mutes: MuteList(publicTags: [["word", "scruples"]], privateTags: []))
    }

    private func note(_ id: String, _ author: String, at time: Double, _ content: String = "gm", replyTo parent: String? = nil,
                      kind: Int = 1, tags extra: [[String]] = []) -> FeedNote {
        FeedNote(id: id, pubkey: author, content: content, createdAt: Date(timeIntervalSince1970: 1_800_000_000 + time),
                 tags: extra + (parent.map { [["e", $0, "", "root"]] } ?? []), kind: kind,
                 repostedBy: kind == 6 ? author : nil)
    }

    private func repost(_ id: String, _ author: String, of original: String, at time: Double) -> FeedNote {
        note(id, author, at: time, "", kind: 6, tags: [["e", original], ["p", ann]])
    }

    private struct Result: Equatable { var before: Int, pill: Int, tap: Int }

    /// `notes` on screen, `pending` behind the pill, `parents` fetched on
    /// their own. `before` is the number the pill said until this change.
    private func run(_ mode: FeedMode, _ layout: Layout, notes: [FeedNote], pending: [FeedNote], parents: [FeedNote] = [],
                     reposts: Bool = true, replies: Bool = true, reach: WebGate.Reach = .web) -> Result {
        func filter(_ list: [FeedNote]) -> [FeedNote] {
            FeedFilterEngine.filterFeedNotes(notes: list, mode: mode, gate: gate, reach: reach, showReposts: reposts,
                                             showReplies: replies, followedPubkeys: follows, ownPubkey: me,
                                             popularFilter: .all, popularNoteScores: [:], keepWordMutedRows: true)
        }
        func muted(_ list: [FeedNote]) -> Set<String> { MutedWordRows.wordMutedIds(list, gate: gate) }
        func threads(_ list: [FeedNote]) -> [FeedThread<FeedNote>] {
            let pool = Dictionary((parents + list).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return FeedThreadGrouping.groupFeed(notes: list, keepFeedOrder: false, blocked: [],
                                                hides: { MutedWordRows.groupingHides($0, mutes: self.gate.mutes) }) { pool[$0] }
        }
        func merged() -> [FeedNote] {
            (notes + FeedIdDedupe.fresh(pending, id: \.id, excluding: Set(notes.map(\.id)))).sorted { $0.createdAt > $1.createdAt }
        }
        /// What the view draws, one id per post or card.
        func drawn(_ list: [FeedNote]) -> Set<String> {
            let hidden = muted(list), readable = list.filter { !hidden.contains($0.id) }
            switch layout {
            case .flat:
                guard mode == .articles else { return Set(readable.map(\.id)) }
                return Set(readable.map { note in note.tags.first { $0[0] == "d" }![1] })
            case .threaded: return Set(threads(list).map(\.rootId)).subtracting(hidden)
            case .people:
                let rows = ByPersonFeed.rows(notes: readable, follows: Set(follows), me: me, lastSeen: [:])
                return Set(rows.flatMap { row in (0..<row.totalCount).map { "\(row.pubkey)\($0)" } })
            case .person: return Set(ByPersonFeed.notes(of: ann, in: readable).map(\.id))
            }
        }
        let shown = filter(notes), visible = filter(pending)
        let held = Set(notes.map(\.id))
        let waiting = NewPostsCount.waiting(pending: pending, visible: visible, mode: mode, shown: shown, isHeld: held.contains,
                                            wordMuted: muted, wholeFeed: { filter(merged()) })
        let view: NewPostsCount.View
        switch layout {
        case .flat: view = .flat
        case .threaded: view = .threaded(cards: NewPostsCount.cardIds(threads(shown)))
        case .people: view = .byPerson(open: nil, follows: Set(follows), me: me, cards: [])
        case .person: view = .byPerson(open: ann, follows: Set(follows), me: me, cards: [])
        }
        return Result(before: visible.count, pill: NewPostsCount.count(waiting, in: view),
                      tap: drawn(filter(merged())).subtracting(drawn(shown)).count)
    }

    /// A bit of everything a timeline can hold and be sent.
    private var onScreen: [FeedNote] {
        [note("reply", bob, at: 50, replyTo: "late"), note("old1", ann, at: 10), note("old2", bob, at: 5)]
    }
    private var late: FeedNote { note("late", ann, at: 40) }
    private var arrived: [FeedNote] {
        [late, note("new", ann, at: 60), note("new2", bob, at: 61), repost("rp", bob, of: "old1", at: 62),
         note("mine", me, at: 63), note("muted", ann, at: 64, "scruples"), note("net", network, at: 65),
         note("out", stranger, at: 66), note("old1", ann, at: 10)]
    }

    func testThePillSaysWhatATapAddsInEveryFeedAndView() {
        for mode in [FeedMode.following, .global, .popular, .discovery, .hashtags] {
            for layout in Layout.allCases where mode == .following || layout == .flat || layout == .threaded {
                for reposts in [true, false] {
                    for replies in [true, false] {
                        let r = run(mode, layout, notes: onScreen, pending: arrived, parents: [late],
                                    reposts: reposts, replies: replies)
                        XCTAssertEqual(r.pill, r.tap, "\(mode) \(layout) reposts \(reposts) replies \(replies)")
                        XCTAssertGreaterThanOrEqual(r.before, r.tap)
                    }
                }
            }
        }
    }

    func testFollowingNumbersBeforeAndAfter() {
        func all(_ layout: Layout) -> Result { run(.following, layout, notes: onScreen, pending: arrived, parents: [late]) }
        XCTAssertEqual(all(.flat), Result(before: 7, pill: 5, tap: 5))
        XCTAssertEqual(all(.threaded), Result(before: 7, pill: 4, tap: 4), "the late post's card is up")
        XCTAssertEqual(all(.people), Result(before: 7, pill: 4, tap: 4), "your own post has no row")
        XCTAssertEqual(all(.person), Result(before: 7, pill: 2, tap: 2), "only the open person's")
    }

    /// A reply came first and brought its post in as the card's head.
    func testAPostWhoseCardIsUpDoesNotCountWhenThreaded() {
        let reply = [onScreen[0]]
        XCTAssertEqual(run(.following, .threaded, notes: reply, pending: [late], parents: [late]), Result(before: 1, pill: 0, tap: 0))
        XCTAssertEqual(run(.following, .threaded, notes: reply, pending: [late]), Result(before: 1, pill: 0, tap: 0),
                       "the card stands there while its post is still loading too")
        XCTAssertEqual(run(.following, .flat, notes: reply, pending: [late], parents: [late]), Result(before: 1, pill: 1, tap: 1))
    }

    /// Another feed's posts, had any been left waiting, and ones it shares.
    func testAnotherFeedsLeftoversDoNotCount() {
        let left = [note("net", network, at: 70), note("out", stranger, at: 71), note("old1", ann, at: 10)]
        for layout in Layout.allCases {
            XCTAssertEqual(run(.following, layout, notes: onScreen, pending: left).pill, 0)
        }
    }

    func testWhatFollowingHidesDoesNotCount() {
        let hidden = [repost("rp", bob, of: "old1", at: 62), note("r", bob, at: 63, replyTo: "old1")]
        XCTAssertEqual(run(.following, .flat, notes: onScreen, pending: hidden, reposts: false, replies: false),
                       Result(before: 0, pill: 0, tap: 0))
        XCTAssertEqual(run(.following, .flat, notes: onScreen, pending: [note("m", ann, at: 64, "scruples")]),
                       Result(before: 1, pill: 0, tap: 0))
    }

    func testAnEditedArticleAddsNothing() {
        func article(_ id: String, _ d: String, at time: Double) -> FeedNote { note(id, ann, at: time, kind: 30023, tags: [["d", d]]) }
        XCTAssertEqual(run(.articles, .flat, notes: [article("a1", "a", at: 1)],
                           pending: [article("a2", "a", at: 2), article("b", "b", at: 3)]), Result(before: 2, pill: 1, tap: 1))
    }

    /// Discover shows one post per distant person: a second one takes its
    /// place, so what counts is what the whole feed then holds.
    func testDiscoverCountsWithItsRation() {
        let two = [note("d1", distant, at: 70), note("d2", distant, at: 71)]
        XCTAssertEqual(run(.discovery, .flat, notes: onScreen, pending: two, reach: .webAndLoose), Result(before: 1, pill: 1, tap: 1))
        let newerUp = [note("d3", distant, at: 90)]
        XCTAssertEqual(run(.discovery, .flat, notes: newerUp, pending: two, reach: .webAndLoose), Result(before: 1, pill: 0, tap: 0))
    }
}
