import SwiftUI

/// Observes the feed/profile state that drives the per-row data cache and routes
/// each change to a targeted incremental updater. Extracted into its own
/// `ViewModifier` so the (large) `FeedView` body stays within the Swift
/// type-checker's budget — the `onChange` type inference happens in this tiny
/// body instead of inline in the main chain.
private struct RowDataCacheObservers: ViewModifier {
    @ObservedObject var feedService: FeedService
    @ObservedObject var nostrService: NostrService
    let onFiltered: () -> Void
    let onLikes: (Set<String>, Set<String>) -> Void
    let onMyReactions: ([String: EngagementTracker.MyReaction], [String: EngagementTracker.MyReaction]) -> Void
    let onReposts: (Set<String>, Set<String>) -> Void
    let onZaps: ([String: Int], [String: Int]) -> Void
    let onProfiles: (Set<String>) -> Void
    let onFollowsChanged: () -> Void
    let onNoteStats: ([String: NoteStats], [String: NoteStats]) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: feedService.filteredNotes) { _, _ in onFiltered() }
            .onChange(of: feedService.likedEventIds) { old, new in onLikes(old, new) }
            .onChange(of: feedService.myReactions) { old, new in onMyReactions(old, new) }
            .onChange(of: feedService.repostedEventIds) { old, new in onReposts(old, new) }
            .onChange(of: feedService.zappedEventIds) { old, new in onZaps(old, new) }
            .onChange(of: nostrService.profileUpdates) { _, signal in onProfiles(signal.pubkeys) }
            // Follow-list changes (follow/unfollow, or an account switch swapping
            // in a different follow list) flip isFollowed/isParentFollowed on
            // potentially every row, so fall back to a full rebuild. Rare event.
            .onChange(of: feedService.followedPubkeys) { _, _ in onFollowsChanged() }
            .onChange(of: feedService.noteStats) { old, new in onNoteStats(old, new) }
            // Blocking can hide a thread's root or an ancestor without
            // changing the visible note list, so regroup on it directly.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in onFiltered() }
    }
}

/// A thread parent / repost original / quoted note just arrived. It changes no
/// row's own id and no other published property, so this is the only thing that
/// can clear a row's loading skeleton once its rowData is cached.
///
/// Its own modifier rather than an eighth `onChange` in `RowDataCacheObservers`:
/// one more link in that chain puts it over the type-checker's budget and the
/// file stops compiling ("unable to type-check this expression in reasonable
/// time"). Any further observer should be a separate modifier too.
private struct ReferencedNoteObserver: ViewModifier {
    @ObservedObject var feedService: FeedService
    let onReferencedNotes: (Set<String>) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: feedService.referencedNoteUpdates) { _, signal in onReferencedNotes(signal.ids) }
            // A note given up on changes its rows too ("unavailable"): rows
            // skip unchanged redraws, so they are re-resolved like an arrival.
            .onChange(of: feedService.unavailableNoteIds) { old, new in
                let given = new.subtracting(old)
                if !given.isEmpty { onReferencedNotes(given) }
            }
    }
}

extension FeedView {
    /// Warms `noteId` itself and the rows just below it — every photo (all of
    /// a carousel's pages, not just the first), avatars, parent and quoted
    /// notes — so they are ready when they scroll or swipe on screen instead
    /// of starting to load there. Already-warmed notes are skipped.
    private func prefetchAhead(ofNote noteId: String) {
        let notes = feedService.filteredNotes
        guard let index = notes.firstIndex(where: { $0.id == noteId }) else { return }
        FeedPrefetcher.warm(notes[index..<min(index + 1 + FeedPrefetcher.lookahead, notes.count)],
                            feedService: feedService, nostrService: nostrService)
    }

    private func prefetchAhead(ofThread rootId: String) {
        guard let index = feedThreads.firstIndex(where: { $0.rootId == rootId }) else { return }
        let upcoming = feedThreads[index..<min(index + 1 + FeedPrefetcher.lookahead, feedThreads.count)]
        // A collapsed card shows its root and first reply; warm those.
        FeedPrefetcher.warm(upcoming.flatMap { $0.entries.prefix(2).map(\.note) },
                            feedService: feedService, nostrService: nostrService)
    }

    /// Keeps a thread line where it was tapped. Opening it closed whatever
    /// was open; if that sat above, the line would slide up, possibly out of
    /// view. A line whose top was already above the screen is brought down
    /// to the top edge.
    ///
    /// The scroll runs with no animation from the line's own geometry change,
    /// so it lands in the same frame as the close. An animated scroll a
    /// runloop later showed as the line jumping and then sliding back.
    func holdThreadLine(_ noteId: String, at y: CGFloat, proxy: ScrollViewProxy) {
        let height = threadLineTops.viewportHeight
        guard height > 0 else { return }
        let fraction = min(max(y / height, 0), 1)
        let anchor = UnitPoint(x: 0.5, y: fraction)
        threadLineTops.hold = (noteId, y, {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                proxy.scrollTo(ThreadLineTops.anchorId(for: noteId), anchor: anchor)
            }
        })
        // The open line sat below the tapped one, so nothing above moved.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [threadLineTops] in
            if threadLineTops.hold?.noteId == noteId { threadLineTops.hold = nil }
        }
    }

    /// Glides a tapped row's top onto the tap landing line, 20 pt under the
    /// toolbar buttons, the same line note detail lands on. Runs a moment
    /// after the tap, once the hold above has landed, so the row first stays
    /// where it was tapped and then moves once, up or down, to the line.
    /// Folded bars come back with it: the post lands under the buttons.
    /// Moves only the list, not `scrolledNoteID`, so a layout switch still
    /// restores the row the reader was on. `stillOpen` skips the move when
    /// another tap has closed or replaced the row in the meantime.
    func glideToLandingLine(_ noteId: String, proxy: ScrollViewProxy, stillOpen: @escaping () -> Bool) {
        ChromeCollapse.shared.reset()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [threadLineTops] in
            let height = threadLineTops.viewportHeight
            guard height > 0, stillOpen() else { return }
            // The hold kept the row still through the close above; left on,
            // it would put the row back where it was tapped.
            if threadLineTops.hold?.noteId == noteId { threadLineTops.hold = nil }
            withAnimation(Motion.scrollJump) {
                proxy.scrollTo(ThreadLineTops.anchorId(for: noteId),
                               anchor: UnitPoint(x: 0.5, y: TapLandingLine.anchorY(viewportHeight: height)))
            }
        }
    }

    /// A feed row with a zero-height marker at its top, the target a layout
    /// switch scrolls back to. No per-row geometry reader: its position was
    /// only read by the condensed feed's open-in-place tap, which is gone
    /// (thread cards record their own lines), and the reader ran on every
    /// row every scroll frame, about 15% of the main thread while scrolling.
    private func heldRow<Row: View>(_ noteId: String, @ViewBuilder row: () -> Row) -> some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 0)
                .id(ThreadLineTops.anchorId(for: noteId))
            row()
        }
    }

    var feedList: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(spacing: 0) {
                        // Anchor for scroll-to-top
                        Color.clear
                            .frame(height: 1)
                            .id("top")

                        if EveryoneBanner.shows(everyone: configService.config.globalShowsEveryone, globalLike: feedService.isGlobalLikeMode) {
                            EveryoneBannerView { setGlobalShowsEveryone(false) }
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                        }

                        if feedService.feedMode == .following && !showsByPerson {
                            FollowingPublicRelaysCard()
                        }

                        if showsByPerson {
                            byPersonFeedView(proxy)
                        } else if feedService.feedMode == .media {
                            mediaGridView
                        } else if feedService.feedMode == .articles {
                            articleListView
                        } else if feedService.feedMode == .recipes {
                            recipeGridView
                        } else if feedService.feedMode == .marketplace {
                            marketplaceGridView
                        } else if feedService.feedMode == .hashtags {
                            hashtagsFeedView
                        } else if feedService.feedMode == .relays {
                            relaysFeedView
                        } else if feedService.feedMode == .music {
                            AudioBrowserView()
                        } else if feedService.feedMode == .live {
                            liveGridView
                        } else {
                            LazyVStack(spacing: 12) {

                        // Loading rows, only until the first relay answers;
                        // then the load's own status while the rest come in.
                        if FeedSpeedPolicy.showsLoadingRows(isLoading: feedService.isLoadingFeed,
                                                            hasNotes: !feedService.notes.isEmpty,
                                                            relayAnswered: feedService.hasFeedAnswer) {
                            ForEach(0..<5, id: \.self) { _ in
                                FeedNoteSkeletonRow()
                                    .padding(.horizontal, 16)
                            }
                        } else if feedService.isLoadingFeed && feedService.notes.isEmpty {
                            Text(feedService.connectionStatus)
                                .font(.appSystem(size: 13))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 24)
                        }

                        if feedService.feedMode == .polls && feedService.filteredNotes.isEmpty && !feedService.isLoadingFeed {
                            PollsEmptyStateView(scope: feedService.pollsFeedMode, status: feedService.pollStatusFilter,
                                                onPost: configService.activeAccountHexPubkey.isEmpty || !configService.activeAccountCanSign ? nil : { modeComposer = .poll })
                        }

                        if feedService.feedMode == .global && feedService.filteredNotes.isEmpty
                            && !(feedService.isLoadingFeed && feedService.notes.isEmpty) {
                            GlobalFeedEmptyState(feedService: feedService)
                        }

                        if isThreadedModeActive {
                            ForEach(feedThreads) { thread in
                                feedThreadCard(thread, proxy: proxy)
                                .postListRow(inset: 12, gap: 12)
                                .transition(newPostsDropping ? NewPostsDropIn.transition : .opacity)
                                .onAppear { prefetchAhead(ofThread: thread.rootId) }
                                .trackFeedVisibility(thread.rootId, in: visibleRows)
                            }
                        } else {
                        ForEach(feedService.filteredNotes) { note in
                            let profile = nostrService.profiles[note.pubkey]
                            let rowData = rowData(for: note)

                            // Optimization: If the parent is the very next note in the feed,
                            // don't show the redundant parent header.
                            let parentIsNext = feedService.parentIsNextNote.contains(note.id)

                            #if os(iOS)
                            heldRow(note.id) {
                                // A tap, not a NavigationLink: the parent preview
                                // inside opens the parent with its own tap, and a
                                // link here would take that tap for the reply.
                                feedNoteRowContent(note: note, profile: profile, rowData: rowData, parentIsNext: parentIsNext)
                                    .contentShape(Rectangle())
                                    .onTapGesture { openNoteDetail(note) }
                                    .environment(\.openNote, openNoteAction)
                            }
                            .transition(newPostsDropping ? NewPostsDropIn.transition : .opacity)
                            .onAppear { prefetchAhead(ofNote: note.id) }
                            .trackFeedVisibility(note.id, in: visibleRows)
                            #else
                            heldRow(note.id) {
                                feedNoteRowContent(note: note, profile: profile, rowData: rowData, parentIsNext: parentIsNext)
                            }
                            .onTapGesture {
                                // On macOS a tap opens the note detail.
                                showingNoteId = note.id
                            }
                            .transition(newPostsDropping ? NewPostsDropIn.transition : .opacity)
                            .onAppear { prefetchAhead(ofNote: note.id) }
                            #endif
                        }
                        }

                        // Infinite scroll sentinel — triggers loadMore when visible.
                        // Threaded: gated on the cards, which a feed switch clears
                        // while `filteredNotes` stays full; else the sentinel sits in
                        // view during that blank and pages an older window.
                        if isThreadedModeActive ? !feedThreads.isEmpty : !feedService.filteredNotes.isEmpty {
                            Color.clear
                                .frame(height: 1)
                                .onAppear { feedService.loadMore() }

                            if feedService.isLoadingFeed {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small).tint(Color.havenPurple)
                                    Text(String(localized: "feed.loading.indicator"))
                                        .font(.appSystem(size: 12, weight: .semibold, design: .monospaced))
                                }
                                .foregroundColor(.secondary)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity)
                            }
                        }

                        // Popular, Catch Up and Underrated are fixed sets: say
                        // the list ended rather than stop on the background.
                        if let dvm = feedService.feedMode.localDvm,
                           LocalDvmFeed.showsEndOfList(mode: dvm,
                                                       hasNotes: isThreadedModeActive ? !feedThreads.isEmpty : !feedService.filteredNotes.isEmpty,
                                                       isLoading: feedService.isLoadingFeed || feedService.isLoadingLocalDvm,
                                                       hasMore: feedService.dvmHasMore) {
                            LocalDvmEndOfListFooter(feed: dvm) { feedService.refresh() }
                        }

                        // Room under the last posts while one is open, so a
                        // tapped post near the end still reaches the line.
                        if let expandedNoteId {
                            FeedBottomRoom(lineTops: threadLineTops, openId: expandedNoteId)
                        }

                    }
                    .coordinateSpace(.named(ThreadLineTops.contentSpace))
                    .environment(\.feedActions, feedActionsValue)
                    .frame(maxWidth: .infinity)
                    // The first post sits on the tap landing line at rest, so
                    // tapping it does not move the list. Less the 1 pt top anchor.
                    .padding(.top, TapLandingLine.gap - 1)
                    .padding(.bottom, 16)
                    }
                    }
                    .tabBarBottomPadding()
                    // The last post scrolls clear of the open meter.
                    .padding(.bottom, fillGuide.meterLift)
                }
                // A switched account gets its own scroll view, cross-faded in at
                // the top. Kept, this one diffed a whole feed of rows into the
                // old scroll offset, held on to the old anchored note when both
                // accounts had it, and then animated a scroll to the top on top
                // of the fade — rows shuffled and slid instead of the feed
                // simply changing.
                .coordinateSpace(.named(ThreadLineTops.coordinateSpace))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    threadLineTops.viewportHeight = $0
                }
                .id(configService.activeAccountHexPubkey)
                .transition(.opacity)
                // At a cold launch FeedView appears before the cached feed is
                // restored (prewarmFromCache), so its own pass grouped
                // nothing, and this list only comes in with that restore:
                // its filteredNotes observer misses the change that brought
                // it. Group what is here now, or the cards stayed blank until
                // the relay was ready and new posts arrived, or the Feed tab
                // was tapped (over a minute on a big account).
                .onAppear {
                    if rowDataCache.isEmpty, !feedService.filteredNotes.isEmpty { rebuildRowDataCache(immediate: true) }
                    if feedThreads.isEmpty, !feedService.filteredNotes.isEmpty { rebuildThreadsIfNeeded(immediate: true) }
                }
                .refreshable {
                    isRefreshing = true
                    // Pulling down takes in the posts waiting behind the New
                    // Posts pill, the only way to reach them with it switched off.
                    if !feedService.pendingNotes.isEmpty { feedService.applyPendingNotes() }
                    feedService.refresh()
                    resortThreads()
                    // Hold the indicator until loading finishes
                    while feedService.isLoadingFeed {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    isRefreshing = false
                }
                .tint(Color.secondary.opacity(0.6))
                .opacity(layoutFadedOut ? 0 : 1)
                .scrollPosition(id: $scrolledNoteID)
                .onChange(of: pendingLayoutAnchor) { _, anchor in
                    guard let anchor else { return }
                    // Next runloop turn, once the new layout's rows exist.
                    let animation = pendingLayoutAnimation
                    DispatchQueue.main.async {
                        withAnimation(animation) { proxy.scrollTo(anchor, anchor: .top) }
                        pendingLayoutAnchor = nil
                        pendingLayoutAnimation = nil
                    }
                }
                .scrollDirectionTracking(feedService: feedService, isAtTop: $isAtTop)
                // By person picked or left: the new list starts at the top,
                // not at the old one's offset (no mode switch runs for it).
                .onChange(of: byPersonOn) { _, _ in scrollByPerson(proxy, to: .top) }
                .onAppear { ByPersonStore.start() }
                .onChange(of: feedService.isLoadingFeed) { _, isLoading in
                    if !isLoading && feedService.shouldScrollToTopOnLoad {
                        // Always cleared, so a leftover never fires later; the
                        // jump only when the reader is still at the top (FeedStayPut).
                        feedService.shouldScrollToTopOnLoad = false
                        guard FeedStayPut.scrollsToTopAfterLoad(isAtTop: isAtTop) else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            withAnimation(Motion.scrollJump) {
                                proxy.scrollTo("top", anchor: .top)
                            }
                        }
                    }
                }
                .onChange(of: feedService.visiblePendingCount) { _, count in
                    // Auto-apply pending notes when autoLoad is on, wherever
                    // the reader is: below the top they stay on the post they
                    // were reading (scheduleAutoLoad). Debounced to prevent
                    // duplicate calls. Not while a tapped post is open: posts
                    // added above would push it off the landing line.
                    if FeedStayPut.autoLoads(enabled: configService.config.autoLoadNewPosts, waiting: count,
                                             isLoading: feedService.isLoadingFeed, postOpen: expandedNoteId != nil) {
                        scheduleAutoLoad(delay: 1.5)
                    }
                }
                .onChange(of: isAtTop) { _, atTop in
                    // When the user scrolls back to the top, auto-apply any
                    // accumulated pending notes if auto-load is enabled.
                    if atTop && configService.config.autoLoadNewPosts && feedService.visiblePendingCount > 0 && !feedService.isLoadingFeed
                        && expandedNoteId == nil {
                        scheduleAutoLoad(delay: 0.5)
                    }
                }
                .onChange(of: expandedNoteId) { _, openId in
                    // Closing a tapped post releases the auto-load it held back.
                    if openId == nil && isAtTop && configService.config.autoLoadNewPosts
                        && feedService.visiblePendingCount > 0 && !feedService.isLoadingFeed {
                        scheduleAutoLoad(delay: 0.5)
                    }
                }
                .modifier(RowDataCacheObservers(
                    feedService: feedService,
                    nostrService: nostrService,
                    onFiltered: { reconcileRowDataCache(); rebuildThreadsIfNeeded() },
                    onLikes: { updateRowDataForLikes(old: $0, new: $1) },
                    onMyReactions: { updateRowDataForMyReactions(old: $0, new: $1) },
                    onReposts: { updateRowDataForReposts(old: $0, new: $1) },
                    onZaps: { updateRowDataForZaps(old: $0, new: $1) },
                    onProfiles: { refreshRowsForPubkeys($0) },
                    onFollowsChanged: { rebuildRowDataCache() },
                    onNoteStats: { updateRowDataForNoteStats(old: $0, new: $1) }
                ))
                .modifier(ReferencedNoteObserver(
                    feedService: feedService,
                    onReferencedNotes: {
                        refreshRowsForReferencedNotes($0)
                        regroupIfGapFilled($0)
                    }
                ))
                // Layout is stored per feed, so switching feeds can switch
                // layout. Regroup now rather than waiting on the next
                // filteredNotes change, which a cached feed may not produce;
                // off the main thread (regroupForFeedSwitch).
                .onChange(of: feedService.feedMode) { _, _ in
                    regroupForFeedSwitch()
                }
                .onChange(of: feedService.feedThreadReplies.count) { _, _ in
                    rebuildThreadsIfNeeded()
                }

                // Floating "New Posts" indicator — shown when auto-load is off,
                // or when auto-load is on but the user has scrolled down.
                // It folds away with the bars; folded, `foldedNewPostsPill`
                // stands in for it in the top bar's row.
                if showsNewPostsButton {
                    Group {
                        #if os(iOS)
                        NewPostsFold(isEnabled: isCompactWidth) {
                            newPostsButton(compact: false) { scrollToTopAfterLoad(proxy) }
                        }
                        #else
                        newPostsButton(compact: false) { scrollToTopAfterLoad(proxy) }
                        #endif
                    }
                    .padding(.top, 12)
                    .ambientPill()
                    // Drops out from under the top bar rather than sliding in
                    // from off-screen above it.
                    .transition(.asymmetric(
                        insertion: .offset(y: -16)
                            .combined(with: .scale(scale: 0.85, anchor: .top))
                            .combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.8))
                    ))
                    .zIndex(1)
                }

            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedTabReselected"))) { _ in
                if !navigationPath.isEmpty {
                    // Inside a note detail — pop back to feed list (keeps scroll position)
                    navigationPath = NavigationPath()
                } else if !isAtTop {
                    // At feed root but scrolled down — scroll to top, with
                    // the threads re-sorted by latest activity.
                    resortThreads(immediate: true)
                    withAnimation(Motion.scrollJump) {
                        proxy.scrollTo("top", anchor: .top)
                    }
                } else {
                    // Already at feed root and at top — refresh
                    FeedService.shared.refresh()
                    resortThreads()
                }
            }
            // Every return to the app re-sorts the threads; while the feed
            // stays on screen their order holds (frozenThreadKeys).
            .onReceive(NotificationCenter.default.publisher(for: Self.appReturnNotification)) { _ in
                resortThreads()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ScrollToTop"))) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(Motion.scrollJump) {
                        proxy.scrollTo("top", anchor: .top)
                    }
                }
            }
            .onChange(of: configService.activeAccountHexPubkey) { _, _ in
                // Identity change flips isOwnNote on every row; rebuild fully so
                // overlapping notes (global/popular feeds) reflect the new account.
                // No scroll to the top: the scroll view is keyed by account, so
                // the new one already starts there, so the at-top state (which
                // gates auto-loading new posts) and the tab bar follow it.
                scrolledNoteID = nil
                isAtTop = true
                ChromeCollapse.shared.reset()
                rebuildRowDataCache()
                resortThreads()
            }
            .onReceive(NotificationCenter.default.publisher(for: .composeFromTabBar)) { note in
                guard (note.object as? Int) == 0, configService.activeAccountCanSign else { return }
                openComposer()
            }
            // ⌘R on an iPad keyboard: the same as pulling down.
            .modifier(RefreshesOnTabCommand(tab: 0, isActive: { !feedService.isLoadingFeed }) {
                if !feedService.pendingNotes.isEmpty { feedService.applyPendingNotes() }
                feedService.refresh()
                resortThreads()
            })
        }
        .overlay(alignment: .bottomTrailing) {
            #if os(iOS)
            // A read-only sign-in can't sign a post, so it gets no Post.
            if configService.activeAccountCanSign {
            ChromeFold(anchor: .bottomTrailing) {
                // Hold or slide up for the post-type fan; a tap is as before.
                PostFanButton(
                    accessibilityLabel: ModeComposer(feedMode: feedService.feedMode)?.accessibilityLabel ?? "Compose new post",
                    onTap: { openComposer() },
                    onPick: openComposer(kind:)
                ) { fanOpen in
                    HStack(spacing: 6) {
                        PostFanGlyph(symbol: ModeComposer(feedMode: feedService.feedMode)?.symbolName ?? "square.and.pencil",
                                     open: fanOpen)
                            .font(.appSystem(size: 15, weight: .bold))
                        Text(ModeComposer(feedMode: feedService.feedMode)?.buttonTitle ?? String(localized: "feed.action.post"))
                            .font(.appSystem(size: 14, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(.onAccent)
                    .frame(height: 48)
                    .padding(.horizontal, 18)
                    .background(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [Color.havenPurple, Color.havenPurpleLight]),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .shadow(color: Color.havenPurple.opacity(0.35), radius: 8, x: 0, y: 4)
                    )
                }
                // Shares the row above the tab bar with the music mini player.
                .modifier(FloatingButtonSlot())
                // Post keeps priority over the Fill your feed meter.
                .padding(.bottom, fillGuide.meterLift)
                .animation(Motion.chrome, value: fillGuide.meterLift)
                .hoverEffect(.lift)
            }
            }
            #else
            MacModeComposeButton(feedMode: feedService.feedMode, canSign: configService.activeAccountCanSign) {
                modeComposer = $0
            }
            #endif
        }
        #if os(iOS)
        .overlay { PostFanOverlay() }
        #endif
    }

    /// The post button writes what the feed shows: a diVine in diVines, an
    /// article in Articles, a recipe in Recipes, a listing in Marketplace,
    /// a note everywhere else. In the Relays feed the note goes only to the
    /// relays the feed reads (nothing picked yet: the picker opens instead).
    private func openComposer() {
        if let composer = ModeComposer(feedMode: feedService.feedMode) {
            modeComposer = composer
        } else if feedService.feedMode == .relays {
            let relays = RelaysFeedStore.shared.selection.selected
            if relays.isEmpty {
                RelaysFeedStore.shared.showingPicker = true
            } else {
                composeContext = ComposeContext(replyTo: nil, quoteTo: nil, targetRelays: relays)
            }
        } else {
            composeContext = ComposeContext(replyTo: nil, quoteTo: nil)
        }
    }

    /// A type picked from the Post fan: that composer, whatever the feed
    /// shows. Song and Episode open the Audio sheet on that type.
    private func openComposer(kind: PostFanKind) {
        if let audio = kind.audioKind {
            AudioPublishSheetState.shared.open(audio)
        } else if let composer = ModeComposer(rawValue: kind.rawValue) {
            modeComposer = composer
        } else {
            composeContext = ComposeContext(replyTo: nil, quoteTo: nil)
        }
    }
}

/// Room under the last posts while one is open, so a tapped post near the
/// end still reaches the landing line. Only what is missing: the list
/// under the open line already counts, so the end of the feed is never a
/// screen of nothing. Its own view, so its measuring redraws only itself.
private struct FeedBottomRoom: View {
    let lineTops: ThreadLineTops
    let openId: String
    /// This room's top in the list's content space; -1 until laid out.
    @State private var top: CGFloat = -1
    /// Redraw once more after a layout pass, as the open line's top may be
    /// written after this view's in the same pass.
    @State private var pass = 0

    var body: some View {
        let below: CGFloat = {
            _ = pass
            guard top >= 0, let lineTop = lineTops.contentTops[openId] else { return -1 }
            return top - lineTop
        }()
        Color.clear
            .frame(height: TapLandingLine.bottomRoom(viewportHeight: lineTops.viewportHeight,
                                                     contentBelowTop: below))
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(ThreadLineTops.contentSpace)).minY
            } action: { y in
                top = y
                DispatchQueue.main.async { pass &+= 1 }
            }
    }
}
