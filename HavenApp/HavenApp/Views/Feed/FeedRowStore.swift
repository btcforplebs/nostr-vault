import SwiftUI

/// The feed's row data and its thread grouping, held by reference.
///
/// As `@State` on `FeedView` these were copied into every `FeedView` value
/// that SwiftUI or a queued work item kept (ForEach content, `rowDataFor`,
/// the debounced rebuilds), and each copy held the dictionary as it was at
/// that moment. Tom's heap snapshot found 24 live row-data dictionaries
/// (44 MB) and 40 thread arrays (sweep 11-01 #3). Every copy of the view
/// shares this one object, so only the current dictionary stays alive.
@MainActor
final class FeedRowStore: ObservableObject {
    @Published var rows: [String: FeedNoteRowData] = [:]
    @Published var threads: [FeedThread<FeedNote>] = [] {
        didSet { knownCardIds = nil }
    }
    /// The posts the thread cards hold, for the New Posts pill's number.
    /// Built when asked for, once per grouping.
    var cardIds: Set<String> {
        if let knownCardIds { return knownCardIds }
        let ids = NewPostsCount.cardIds(threads)
        knownCardIds = ids
        return ids
    }
    private var knownCardIds: Set<String>?
    /// Popular rank per note id; see `updatePopularRanks`.
    @Published var popularRanks: [String: Int] = [:]
    /// Bumped by every thread rebuild, so an off-main grouping that a newer
    /// rebuild overtook is dropped rather than applied.
    var threadGeneration = 0
    /// The first generation that may fill an empty threaded feed: a grouping
    /// begun before the feed was cleared (switch, layout off) is never shown.
    var threadFloor = 0
    /// The newest generation shown, so an older result can't replace it.
    var appliedThreadGeneration = 0
    /// Rebuild bookkeeping, never drawn. Plain vars, not FeedView `@State`:
    /// each new work item was a state change, so a regroup while the Feed was
    /// hidden still ran FeedView.body (Tron, #2704 review).
    var cacheRebuildWork: DispatchWorkItem?
    var threadRebuildWork: DispatchWorkItem?
    var gapRegroupScheduled = false
    /// The reader asked for a re-sort (`resortThreads`): the next grouping
    /// lands whole, also with a post open.
    var resortAsked = false
    /// A regroup changed cards above the open post and left them as shown
    /// (`FeedThreadRegroup.underOpenPost`): they land when it closes.
    var aboveOpenWaits = false
    /// The last line of a thread "Show fewer" folded over the open post while
    /// cards waited above it: held in place when they land.
    var foldedLineId: String?
    /// See FeedView's `frozenThreadKeys`.
    var frozenThreadKeys: [String: Date] = [:]
    /// Rows drawn before they were in `rows`; see `FeedRowDrafts`. Not
    /// published: it is written while the feed draws.
    var drafts = FeedRowDrafts<FeedNoteRowData>()
    /// The note each draft was drawn for, so the update paths can find a
    /// drafted row that is not in `filteredNotes` (a root pulled in, a Global
    /// reply). May hold notes whose draft is gone; read it via `draftedNotes`.
    var draftNotes: [String: FeedNote] = [:]

    #if os(macOS)
    /// The account and feed these rows were built for, noted when the Mac
    /// Feed page goes. The store outlives the page (FeedScreenWatch.macWindow),
    /// and an account or feed switch made on another page reaches no Feed
    /// handler: a return under a different pair starts from empty rather than
    /// draw the old account's cards for a frame (Tron, #3391 review).
    var builtFor: BuiltFor?
    struct BuiltFor: Equatable {
        let account: String
        let mode: FeedMode
    }

    /// Drops every row, thread and pending rebuild, as a fresh store. Any
    /// off-main grouping still running is never applied.
    func reset() {
        cacheRebuildWork?.cancel(); cacheRebuildWork = nil
        threadRebuildWork?.cancel(); threadRebuildWork = nil
        gapRegroupScheduled = false
        threadGeneration &+= 1
        threadFloor = threadGeneration &+ 1
        rows = [:]
        threads = []
        popularRanks = [:]
        frozenThreadKeys = [:]
        drafts.removeAll()
        draftNotes = [:]
        builtFor = nil
    }
    #endif

    /// The notes of the drafts still held.
    var draftedNotes: [FeedNote] {
        draftNotes.values.filter { drafts.rows[$0.id] != nil }
    }
}

extension FeedView {
    /// Pre-resolved row data by note id; see `FeedRowStore`.
    var rowDataCache: [String: FeedNoteRowData] {
        get { rowStore.rows }
        nonmutating set { rowStore.rows = newValue }
    }

    /// The row data a drawn row shows: the cache's, else resolved once and
    /// kept as a draft until the next reconcile files it.
    func rowData(for note: FeedNote) -> FeedNoteRowData {
        rowStore.drafts.row(id: note.id, cached: rowStore.rows[note.id]) {
            rowStore.draftNotes[note.id] = note
            return FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService)
        }
    }

    /// Conversations built from `filteredNotes` for threaded mode. Rebuilt on
    /// the same signals as the row-data cache and left empty in the other two
    /// layouts so nothing is grouped that will never be drawn.
    var feedThreads: [FeedThread<FeedNote>] {
        get { rowStore.threads }
        nonmutating set { rowStore.threads = newValue }
    }
}
