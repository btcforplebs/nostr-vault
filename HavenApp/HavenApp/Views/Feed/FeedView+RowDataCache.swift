import SwiftUI

extension FeedView {
    // MARK: - Row Data Cache

    /// Rebuild the per-row data cache for all currently visible filtered notes.
    /// Called when the underlying data changes (notes, likes, profiles, etc.)
    /// so the ForEach loop can reuse cached values instead of calling resolve()
    /// on every unrelated SwiftUI re-render.
    ///
    /// This method is debounced to prevent expensive synchronous operations
    /// during active scrolling, especially when scrolling to the top triggers
    /// auto-loading of pending notes.
    /// Regroup the feed into conversations. A no-op unless threaded mode is on,
    /// and debounced like the row-data cache so a burst of arriving notes
    /// doesn't regroup the timeline once per note.
    /// `immediate` groups on the main thread before the next frame, for a
    /// fresh view with nothing to show yet. `offMainNow` skips the debounce
    /// but still groups off the main thread (a feed switch).
    func rebuildThreadsIfNeeded(immediate: Bool = false, offMainNow: Bool = false) {
        // The Hashtags feed groups its own two sections (HashtagsFeedSection).
        guard isThreadedModeActive, feedService.feedMode != .hashtags else {
            threadRebuildWork?.cancel()
            rowStore.threadGeneration &+= 1
            rowStore.threadFloor = rowStore.threadGeneration &+ 1
            if !feedThreads.isEmpty { feedThreads = [] }
            frozenThreadKeys = [:]
            return
        }

        threadRebuildWork?.cancel()
        let work = DispatchWorkItem { [self] in
            let blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
            let mutes = MuteListStore.shared.active
            // The local DVM feeds and Global hold only top-level posts, so their replies
            // are fetched separately for this view, and the feed's own order
            // is kept: a reply landing later doesn't reshuffle the posts.
            let fetchesReplies = feedService.feedMode.isLocalDvm || feedService.feedMode == .global
            if fetchesReplies {
                feedService.loadFeedThreadReplies(rootIds: feedService.filteredNotes.map(\.id))
            }
            let notes = fetchesReplies ? feedService.filteredNotes + feedService.feedThreadReplies : feedService.filteredNotes
            // Replies off: the feed's own (chronological) order, not activity.
            let keepFeedOrder = FeedThreadGrouping.keepsFeedOrder(
                fetchesReplies: fetchesReplies, showReplies: ConfigService.shared.config.showReplies)
            // What findNote reads for an event id, taken now (copy-on-write,
            // so free) so the grouping can run off the main thread.
            let parents = feedService.parentNotesCache
            let index = feedService.noteIndex
            let wordMuted = feedService.mutedWordNoteIds
            rowStore.threadGeneration &+= 1
            let generation = rowStore.threadGeneration
            if immediate {
                rowStore.appliedThreadGeneration = generation
                applyThreads(Self.groupThreads(notes: notes, keepFeedOrder: keepFeedOrder, blocked: blocked,
                                               mutes: mutes, wordMuted: wordMuted, parents: parents, index: index),
                             keepFeedOrder: keepFeedOrder, atOnce: true)
                return
            }
            // Grouping the whole feed was the biggest main-thread cost while
            // a feed streamed in (Tom's sweep 11-01 #5).
            FeedThreadRegroup.offMain({
                Self.groupThreads(notes: notes, keepFeedOrder: keepFeedOrder, blocked: blocked,
                                  mutes: mutes, wordMuted: wordMuted, parents: parents, index: index)
            }, isCurrent: {
                FeedThreadRegroup.shouldApply(generation: generation, current: rowStore.threadGeneration,
                                              floor: rowStore.threadFloor,
                                              lastApplied: rowStore.appliedThreadGeneration,
                                              showingNothing: feedThreads.isEmpty)
            }, apply: {
                rowStore.appliedThreadGeneration = generation
                applyThreads($0, keepFeedOrder: keepFeedOrder)
            })
        }
        threadRebuildWork = work

        if immediate || offMainNow {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
    }

    /// A feed switch: regroup the new feed off the main thread. Grouping it
    /// synchronously here was a main-thread stall on every switch in
    /// threaded layout. The cards on screen belong to the feed just left, so
    /// they come down now rather than stand under the new feed's name until
    /// its grouping lands a moment later.
    func regroupForFeedSwitch() {
        MutedWordReveal.shared.leaveFeed()
        frozenThreadKeys = [:]
        if isThreadedModeActive, !feedThreads.isEmpty { feedThreads = [] }
        // rebuildThreadsIfNeeded bumps the generation once: this switch's
        // grouping is the first that may fill the cleared feed.
        rowStore.threadFloor = rowStore.threadGeneration &+ 1
        rebuildThreadsIfNeeded(offMainNow: true)
    }

    /// The feed grouped into conversations. Pure, so it can run off the main
    /// thread: `parents` and `index` stand in for `FeedService.findNote`.
    nonisolated static func groupThreads(notes: [FeedNote], keepFeedOrder: Bool, blocked: Set<String>,
                                         mutes: MuteList = .empty, wordMuted: Set<String> = [],
                                         parents: [String: FeedNote],
                                         index: [String: FeedNote]) -> [FeedThread<FeedNote>] {
        FeedThreadGrouping.groupFeed(notes: notes, keepFeedOrder: keepFeedOrder, blocked: blocked,
                                     hides: { MutedWordRows.groupingHides($0, mutes: mutes) },
                                     isWordMuted: { wordMuted.contains($0.id) || MutedWordRows.hiddenByWordsOnly($0, mutes: mutes) }) {
            parents[$0] ?? index[$0]
        }
    }

    /// Shows a grouping: ordered by activity, but frozen while the feed is
    /// on screen. A loading feed sorts freely: it is being refilled anyway.
    /// A feed kept in its own order (Global, DVM feeds, replies off) is shown as built.
    private func applyThreads(_ built: [FeedThread<FeedNote>], keepFeedOrder: Bool, atOnce: Bool = false) {
        // Something moves the list (a finger, a fling, one of our springs): a
        // regroup now would change heights under it. Land it when the list
        // rests, unless a newer grouping has been applied by then, or the
        // feed was cleared (a feed or layout switch raises the floor past
        // this grouping). An empty feed has nothing to disturb, and a move's
        // own regroup (`atOnce`) is part of it.
        guard atOnce || feedThreads.isEmpty || MotionStage.feed.isResting else {
            let generation = rowStore.appliedThreadGeneration
            MotionStage.feed.whenStill {
                guard rowStore.appliedThreadGeneration == generation, generation >= rowStore.threadFloor,
                      isThreadedModeActive else { return }
                applyThreads(built, keepFeedOrder: keepFeedOrder)
            }
            showOlderThreads(built, keepFeedOrder: keepFeedOrder)
            return
        }
        let placed = FeedThreadGrouping.placeThreads(
            built, frozenKeys: frozenThreadKeys,
            keepsFeedOrder: keepFeedOrder, isLoading: feedService.isLoadingFeed)
        // A post is open and the reader didn't ask for a re-sort: only what is
        // under its card lands, so it can't move. Putting it back after the
        // cards above changed (`holdOpenPost`) came a frame late.
        if !atOnce, !newPostsDropping, !rowStore.resortAsked, let expandedNoteId,
           let kept = FeedThreadRegroup.underOpenPost(placed.threads, shown: feedThreads, openNoteId: expandedNoteId) {
            (feedThreads, frozenThreadKeys) = (kept.threads, placed.keys)
            if kept.waits { rowStore.aboveOpenWaits = true }
            fetchMissingRoots(of: feedThreads)
            return
        }
        rowStore.resortAsked = false
        rowStore.aboveOpenWaits = false
        let place = { (feedThreads, frozenThreadKeys) = placed }
        if !atOnce, !newPostsDropping { holdOpenPost() }
        // New posts dropping in at the top: the new cards come down with them.
        if newPostsDropping, !atOnce { MotionStage.feed.move(place) } else { place() }
        if let line = heldLineId, !atOnce {
            findOpenPost(in: feedThreads.first { $0.entries.contains { $0.note.id == line } }?.id)
        }
        rowStore.foldedLineId = nil
        fetchMissingRoots(of: feedThreads)
    }

    /// An older page that came in while the list moves goes on under the
    /// last card now, where it disturbs nothing: held back, a fling would run
    /// into the end of the list. The full regroup still follows at rest.
    private func showOlderThreads(_ built: [FeedThread<FeedNote>], keepFeedOrder: Bool) {
        let placed = FeedThreadGrouping.placeThreads(
            built, frozenKeys: frozenThreadKeys,
            keepsFeedOrder: keepFeedOrder, isLoading: feedService.isLoadingFeed).threads
        let older = FeedThreadRegroup.older(in: placed, than: feedThreads, keepsFeedOrder: keepFeedOrder)
        guard !older.isEmpty else { return }
        feedThreads += older
        fetchMissingRoots(of: older)
    }

    private func fetchMissingRoots(of threads: [FeedThread<FeedNote>]) {
        // Ask for every missing root now, in one batch, rather than from
        // each card's onAppear: a fast scroll reaches cards faster than a
        // relay round trip, so each one sat on its loading header.
        // fetchMissingNote dedupes, so a rebuild re-asks nothing in flight.
        for thread in threads where thread.root == nil {
            feedService.fetchMissingNote(id: thread.rootId)
        }
    }

    #if os(iOS)
    static let appReturnNotification = UIApplication.willEnterForegroundNotification
    #else
    static let appReturnNotification = NSApplication.didBecomeActiveNotification
    #endif

    /// Re-sort the threaded feed by latest activity. Only on the reader's
    /// say-so: pull, the New Posts pill, the Feed tab, a feed, layout or
    /// account switch, and every return to the app.
    func resortThreads(immediate: Bool = false) {
        frozenThreadKeys = [:]
        rowStore.resortAsked = true
        rebuildThreadsIfNeeded(immediate: immediate)
    }

    func rebuildRowDataCache(immediate: Bool = false) {
        // Cancel any pending rebuild to avoid redundant work
        cacheRebuildWork?.cancel()

        let work = DispatchWorkItem { [self] in
            var newCache: [String: FeedNoteRowData] = [:]
            newCache.reserveCapacity(feedService.filteredNotes.count)
            for note in feedService.filteredNotes {
                newCache[note.id] = FeedNoteRowData.resolve(
                    for: note,
                    feedService: feedService,
                    nostrService: nostrService
                )
            }
            rowStore.drafts.removeAll()
            rowStore.draftNotes = [:]
            rowDataCache = newCache
        }

        cacheRebuildWork = work

        if immediate {
            // Execute immediately for initial load
            work.perform()
        } else {
            // Use a short delay to batch multiple rapid changes together.
            // During scrolling, this prevents blocking the main thread.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
    }

    // MARK: - Incremental row-data cache updates
    //
    // `rebuildRowDataCache` (above) re-resolves EVERY visible note and is kept
    // only for the initial on-appear build. Steady-state changes (a like, a zap,
    // one profile arriving) used to trigger that full rebuild too — re-resolving
    // up to 800 rows to reflect a one-row change, ~100+ times during boot as
    // profile metadata streams in one pubkey at a time. The handlers below update
    // only the rows that actually changed. `resolve()` is reused verbatim, so the
    // resulting rowData is identical to a full rebuild.

    /// Reconcile the cache against `filteredNotes` after the visible set changes:
    /// keep entries for notes still present, file the rows drawn since the last
    /// reconcile (`rowStore.drafts`), drop removed ones, and repair a row whose
    /// parent / reposted-original has arrived since it was resolved (the only
    /// way a row's resolved data can change without its own id changing).
    /// A note never drawn is not resolved here; it resolves when it scrolls in
    /// (`rowData(for:)`). Resolving every note here was most of the main-thread
    /// cost of a feed switch. Debounced like the full rebuild.
    func reconcileRowDataCache() {
        cacheRebuildWork?.cancel()
        let work = DispatchWorkItem { [self] in
            rowStore.draftNotes = [:]
            let mutes = MuteListStore.shared.active
            rowDataCache = FeedRowDataFill.reconcile(
                notes: feedService.filteredNotes,
                id: \.id,
                cache: rowDataCache,
                drafts: rowStore.drafts.take(),
                needsRepair: { note, known in
                    // A previously-unresolved cross-note dependency (the parent
                    // note, or a kind-6 repost's original) that resolves now.
                    let parentArrived = known.parentNote == nil
                        && note.parentEventId.flatMap { feedService.findNote(id: $0) } != nil
                    let originalArrived = note.kind == 6 && note.content.isEmpty && known.resolvedOriginal == nil
                        && note.repostedEventId.flatMap { feedService.findNote(id: $0) } != nil
                    // The mute list changed under a drawn parent preview.
                    let parentMuteChanged = known.parentNote.map { mutes.hides($0) != known.parentMuted } ?? false
                    return parentArrived || originalArrived || parentMuteChanged
                },
                resolve: { FeedNoteRowData.resolve(for: $0, feedService: feedService, nostrService: nostrService) }
            )
        }
        cacheRebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    /// Re-resolve only the cached rows whose id is in `ids`. Reassigns the cache
    /// (triggering a SwiftUI update) only if something actually changed —
    /// `FeedNoteRowData: Equatable` makes that comparison free.
    private func resolveRows(matching ids: Set<String>) {
        guard !ids.isEmpty else { return }
        // A repost row shows its original's likes, zaps and counts, which are
        // keyed by the original's id, not the row's.
        var ids = ids
        for note in rowNotesToScan where note.kind == 6 {
            if let refId = note.repostedEventId, ids.contains(refId) { ids.insert(note.id) }
        }
        // A drawn row not filed yet (one outside `filteredNotes` is never
        // filed) resolves fresh on its next draw. Only matching drafts go, so
        // an update that changes no row still costs nothing.
        if rowStore.drafts.remove(ids: ids) { rowStore.objectWillChange.send() }
        var updated = rowDataCache
        var didChange = false
        for id in ids {
            guard rowDataCache[id] != nil, let note = feedService.findNote(id: id) else { continue }
            let resolved = FeedNoteRowData.resolve(for: note, feedService: feedService, nostrService: nostrService)
            if updated[id] != resolved {
                updated[id] = resolved
                didChange = true
            }
        }
        if didChange { rowDataCache = updated }
    }

    /// The notes the update paths scan for affected rows: the feed's, plus
    /// drafted rows outside it (a root pulled in from the caches, a Global
    /// reply, a Hashtags note), which would otherwise keep older data.
    private var rowNotesToScan: [FeedNote] {
        let drafted = rowStore.draftedNotes
        return drafted.isEmpty ? feedService.filteredNotes : feedService.filteredNotes + drafted
    }

    /// likedEventIds is keyed by `note.id`, so the symmetric difference is exactly
    /// the set of affected rows.
    func updateRowDataForLikes(old: Set<String>, new: Set<String>) {
        resolveRows(matching: old.symmetricDifference(new))
    }

    /// myReactions is keyed by `note.id`: a changed emoji leaves likedEventIds
    /// alone, so it needs its own refresh.
    func updateRowDataForMyReactions(old: [String: EngagementTracker.MyReaction],
                                             new: [String: EngagementTracker.MyReaction]) {
        var changed = Set<String>()
        for (id, rx) in new where old[id]?.content != rx.content { changed.insert(id) }
        for id in old.keys where new[id] == nil { changed.insert(id) }
        resolveRows(matching: changed)
    }

    /// zappedEventIds is a `[noteID: amount]` dict; collect ids whose amount was
    /// added, removed, or changed.
    func updateRowDataForZaps(old: [String: Int], new: [String: Int]) {
        var changed = Set<String>()
        for (id, amount) in new where old[id] != amount { changed.insert(id) }
        for id in old.keys where new[id] == nil { changed.insert(id) }
        resolveRows(matching: changed)
    }

    /// repostedEventIds is keyed by `repostCheckId = repostedEventId ?? id`, which
    /// differs from `note.id` for kind-6 repost rows. Map the changed keys back to
    /// the affected row ids with the same expression `resolve()` uses.
    func updateRowDataForReposts(old: Set<String>, new: Set<String>) {
        let changedKeys = old.symmetricDifference(new)
        guard !changedKeys.isEmpty else { return }
        var ids = Set<String>()
        for note in rowNotesToScan {
            let repostCheckId = note.repostedEventId ?? note.id
            if changedKeys.contains(repostCheckId) { ids.insert(note.id) }
        }
        resolveRows(matching: ids)
    }

    /// A batch of profiles changed. Re-resolve only rows that reference any of
    /// those pubkeys as author, displayPubkey, parent author, reposter, or
    /// replyTo — every profile-dependent field `resolve()` reads.
    func refreshRowsForPubkeys(_ pubkeys: Set<String>) {
        guard !pubkeys.isEmpty else { return }
        var ids = Set<String>()
        for note in rowNotesToScan {
            if pubkeys.contains(note.pubkey)
                || (note.repostedBy.map(pubkeys.contains) ?? false)
                || (note.replyToPubkey.map(pubkeys.contains) ?? false) {
                ids.insert(note.id)
                continue
            }
            // parent author
            if let parentId = note.parentEventId,
               let parent = feedService.findNote(id: parentId),
               pubkeys.contains(parent.pubkey) {
                ids.insert(note.id)
                continue
            }
            // kind-6 repost: original author drives displayPubkey/displayProfile
            if note.kind == 6, note.content.isEmpty,
               let refId = note.repostedEventId,
               let original = feedService.findNote(id: refId),
               pubkeys.contains(original.pubkey) {
                ids.insert(note.id)
            }
        }
        resolveRows(matching: ids)
    }

    /// Referenced notes (thread parents, kind-6 originals, quoted notes) just
    /// arrived — re-resolve only the rows that reference them, so the parent
    /// preview replaces its skeleton immediately instead of waiting for an
    /// unrelated change to force a rebuild.
    func refreshRowsForReferencedNotes(_ arrivedIds: Set<String>) {
        var rows = ReferencedNoteRepair.rowsNeedingRepair(notes: rowNotesToScan, arrivedIds: arrivedIds)
        // An empty-content repost draws its original's quotes, which the
        // rule above (the row's own references) does not see.
        for note in rowNotesToScan where note.kind == 6 && note.content.isEmpty {
            guard let refId = note.repostedEventId, let original = feedService.findNote(id: refId),
                  original.quotedEventIds.contains(where: arrivedIds.contains) else { continue }
            rows.insert(note.id)
        }
        resolveRows(matching: rows)
    }

    /// A fetched ancestor changes the *shape* of the timeline, not just a row:
    /// the thread grouping is built from `filteredNotes` plus whatever
    /// `findNote` could resolve at the time, so a root that arrives afterwards
    /// is invisible to it until something else touches the note list. That is
    /// what left a thread card stuck on "Loading the start of this thread..."
    /// on a quiet feed — the root had arrived, nobody regrouped.
    ///
    /// Only a note that fills a gap in the current grouping can change it, so
    /// the rebuild is gated on that rather than run for every referenced note
    /// (quotes and repost originals arrive constantly and change nothing here).
    func regroupIfGapFilled(_ arrivedIds: Set<String>) {
        guard isThreadedModeActive, !arrivedIds.isEmpty else { return }
        var gapIds = Set(feedThreads.lazy.filter { $0.root == nil }.map(\.rootId))
        for note in feedService.filteredNotes {
            if let parentId = note.parentEventId { gapIds.insert(parentId) }
        }
        guard !arrivedIds.isDisjoint(with: gapIds) else { return }
        // Roots stream in every ~0.1 s while a feed fills, and each rebuild
        // regroups the whole feed on the main thread; per batch, that kept
        // the phone hot. Regroup at most every 0.4 s. A throttle, not a
        // debounce: a steady stream must not postpone the regroup forever.
        guard !gapRegroupScheduled else { return }
        gapRegroupScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            gapRegroupScheduled = false
            rebuildThreadsIfNeeded()
        }
    }

    /// noteStats changed — re-resolve rows whose stats actually differ.
    func updateRowDataForNoteStats(old: [String: NoteStats], new: [String: NoteStats]) {
        var changed = Set<String>()
        for (id, stats) in new where old[id] != stats { changed.insert(id) }
        resolveRows(matching: changed)
    }

    // MARK: - Auto-load debounce

    /// Schedules a debounced `applyPendingNotes()` call, cancelling any
    /// previously pending call so only one fires at a time.
    func scheduleAutoLoad(delay: Double) {
        autoLoadWork?.cancel()
        let work = DispatchWorkItem { [self] in
            // Nobody asked for these: not under a finger, a fling or a move.
            MotionStage.feed.whenResting {
                guard FeedStayPut.autoLoads(enabled: configService.config.autoLoadNewPosts,
                                            waiting: feedService.pendingNotes.count,
                                            isLoading: feedService.isLoadingFeed,
                                            postOpen: expandedNoteId != nil) else { return }
                // At the top the new posts drop in and push the feed down.
                if FeedStayPut.dropsIn(isAtTop: isAtTop) {
                    dropInPendingNotes()
                    return
                }
                applyPendingKeepingPlace()
            }
        }
        autoLoadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Below the top, the post being read stays put while the new ones go in
    /// above it (the layout switch's anchor, FeedView+Layout).
    func applyPendingKeepingPlace() {
        // Back from another tab the visible-row set is empty (rows left it
        // on hide), so fall back to the scroll position, which survives.
        let reading = FeedStayPut.keepsReading(isAtTop: isAtTop) ? (topVisibleNoteId() ?? scrolledNoteID) : nil
        feedService.applyPendingNotes()
        if let reading, let row = rowId(showing: reading) {
            pendingLayoutAnimation = nil
            pendingLayoutAnchor = row
        }
    }

    /// Back on the Feed after changes came in while it was hidden. The
    /// hidden Feed used to apply waiting posts as they came; now they are
    /// applied here, before the first frame, with no drop-in: nobody saw
    /// them arrive, and doing it 1.5 s later would move the feed just as
    /// you start reading (Tron, #2704 review).
    func autoLoadOnReturn() {
        guard FeedStayPut.autoLoads(enabled: configService.config.autoLoadNewPosts,
                                    waiting: feedService.pendingNotes.count,
                                    isLoading: feedService.isLoadingFeed,
                                    postOpen: expandedNoteId != nil) else { return }
        autoLoadWork?.cancel()
        applyPendingKeepingPlace()
    }

    /// At the top: the waiting posts drop in from behind the top bar and push
    /// the feed down. In the threaded layout nothing moves until the cards
    /// regroup a moment later, so the move is `applyThreads`'s then; only the
    /// New Posts pill leaves at once.
    func dropInPendingNotes() {
        newPostsDropWork?.cancel()
        newPostsDropping = true
        if isThreadedModeActive {
            withAnimation(Motion.tapOpen) { feedService.applyPendingNotes() }
        } else {
            MotionStage.feed.move { feedService.applyPendingNotes() }
        }
        // A regroup that waits for a finger still drops in: it goes first.
        let work = DispatchWorkItem { MotionStage.feed.whenResting { newPostsDropping = false } }
        newPostsDropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NewPostsDropIn.window, execute: work)
    }

    // MARK: - Feed Actions (environment for FeedNoteRow)

    /// Built once per FeedView (`feedActions`), not on every body pass: a new
    /// struct of closures changed the environment value each time and
    /// invalidated every row under it (Feed perf review 11-27 #3).
    var feedActionsValue: FeedActions { feedActions }
}
