import SwiftUI
import Combine

extension FeedView {
    /// The feed, with the music mini player docked at the bottom where
    /// there's no iPhone tab bar to carry it (iPad, Mac).
    var rootContent: some View {
        rootContentBase.modifier(MiniPlayerInset())
    }

    /// Following and Discover never show a blank list (FeedRetryRule).
    private var retryScreen: FeedRetryRule.Screen {
        guard FeedRetryRule.covers(feedService.feedMode) else { return .feed }
        return FeedRetryRule.screen(
            hasPosts: !feedService.filteredNotes.isEmpty,
            loading: feedService.isLoadingFeed || feedService.isLoadingExtendedNetwork || feedService.isLoadingContacts)
    }

    private var rootContentBase: some View {
        ZStack {
            // Match the platform theme background
            Color.platformWindowBackground.ignoresSafeArea()

            Group {
                // Only show the full-screen contact-loading spinner when there
                // are no cached notes to render. Once a snapshot has been
                // restored (or notes have streamed in), the background sync
                // is surfaced via the inline `syncingPill` instead.
                // "You aren't following anyone" is a conclusion, and it needs a
                // finished contact load behind it. Deriving it from the loading
                // flags alone made it true for the first seconds of every
                // launch, before anything had started. FollowingFeedState owns
                // that rule and is unit-tested; the view only asks.
                let isFollowSetFeed = feedService.isFollowSetMode
                    || (feedService.feedMode == .media && feedService.mediaFeedMode == .following)
                let placeholder = FollowingFeedState.decide(
                    followCount: feedService.followedPubkeys.count,
                    hasAttemptedContactLoad: feedService.hasAttemptedContactLoad,
                    isLoadingContacts: feedService.isLoadingContacts,
                    isLoadingFeed: feedService.isLoadingFeed,
                    hasNotes: !feedService.notes.isEmpty
                )
                let showLoadingContacts = isFollowSetFeed && placeholder == .loading
                let showEmptyState = isFollowSetFeed && placeholder == .empty

                if feedService.feedMode == .reels {
                    reelsFeedView
                } else if relayManager.isImporting && feedService.notes.isEmpty {
                    // The relay is busy importing (I use Nostr's "Keep it
                    // running"), so nothing loads until it's back.
                    importingFeedView.waitingPostsOnTop()
                } else if showLoadingContacts {
                    loadingContactsView.waitingPostsOnTop()
                } else if feedService.feedMode == .discovery && feedService.isLoadingExtendedNetwork && feedService.notes.isEmpty {
                    loadingExtendedNetworkView.waitingPostsOnTop()
                } else if feedService.feedMode.isLocalDvm && feedService.isLoadingLocalDvm && feedService.notes.isEmpty {
                    loadingPopularView.waitingPostsOnTop()
                } else if showEmptyState {
                    emptyStateView.waitingPostsOnTop()
                } else if feedService.feedMode == .discovery && feedService.extendedNetworkPubkeys.isEmpty && !feedService.isLoadingFeed && !feedService.isLoadingExtendedNetwork {
                    emptyDiscoveryStateView.waitingPostsOnTop()
                } else if feedService.feedMode.isLocalDvm && feedService.filteredNotes.isEmpty && !feedService.isLoadingFeed && !feedService.isLoadingLocalDvm {
                    emptyPopularStateView.waitingPostsOnTop()
                } else if retryScreen == .loading {
                    loadingExtendedNetworkView.waitingPostsOnTop()
                } else if retryScreen == .retry {
                    FeedRetryView(feedService: feedService).waitingPostsOnTop()
                } else {
                    feedList
                }
            }
            .transition(.opacity)
            .animation(Motion.fade, value: configService.activeAccountHexPubkey)
        }
        .filterNoteHost(toolbarNote)
        .background {
            if feedService.feedMode == .music {
                MusicToolbarNoteObserver(model: toolbarNote)
            }
        }
        .onChange(of: toolbarState) { old, new in
            if let note = new.note(changedFrom: old) { toolbarNote.show(note) }
        }
        // Here, not on `feedList`: the list can be off screen in the switch, and
        // the threaded cards would come back as the previous account's.
        .onChange(of: feedService.loadedSnapshotNpub) { _, _ in
            rebuildRowDataCache()
            regroupForFeedSwitch()
        }
        #if os(iOS)
        // Posts fade out under the clock and the pills: the soft edge, as
        // in note detail. Not the hard one (#1651: a black bar), and not a
        // band of our own (its last ~13 pt read as a cut line).
        .softTopScrollEdge(hidden: !FeedTopFade.shows(isReels: feedService.feedMode == .reels,
                                                       floatingBar: noteDetailSelection != nil))
        .feedTopBar(height: noteDetailSelection != nil ? PadTopBar.height : PadTopBar.phoneHeight) {
            feedLeadingBarItem
        } trailing: {
            feedTrailingBarItem
        }
        #endif
        .onAppear {
            feedService.markViewed()
            // The row cache and the thread grouping are kept up to date by
            // RowDataCacheObservers while this view lives behind another tab
            // or under a pushed thread, so a return here does not resolve
            // every row again: that blocked the main thread for the whole
            // feed on each tab switch back and each thread closed. A fresh
            // view (empty cache) still builds everything before its first frame.
            #if os(macOS)
            // Back on the Mac's Feed with rows from the last visit
            // (FeedScreenWatch.macWindow): those draw now, and what changed
            // while the page was gone (no observers ran) is resolved just after.
            // Rows built for another account or feed are dropped first and
            // built before the first frame, as a fresh view did.
            if rowStore.builtFor != macRowsKey { rowStore.reset() }
            if rowDataCache.isEmpty { rebuildRowDataCache(immediate: true) } else { rebuildRowDataCache() }
            // Each return re-sorts the threads by activity, as a fresh view
            // did; while the page stays up their order holds.
            if feedThreads.isEmpty { resortThreads(immediate: true) } else { resortThreads() }
            #else
            if rowDataCache.isEmpty { rebuildRowDataCache(immediate: true) }
            if feedThreads.isEmpty { rebuildThreadsIfNeeded(immediate: true) }
            #endif
            // Resume if previously paused (e.g. view disappeared while in menu bar).
            if feedService.isPaused {
                feedService.resumeFeed()
                return
            }
            // Wait for relay to be ready before loading feed to avoid OOM
            // from relay + feed + media all starting simultaneously. This covers
            // the case where the relay was ALREADY ready before the view appeared
            // (so FeedService's readiness observer's transition was missed/deduped).
            // Once-ready and follow-set/relay changes after this are driven by
            // FeedService.reconcileFeedSubscriptions via its relay-readiness observer.
            if relayManager.isReadyForConnections && feedService.notes.isEmpty && !feedService.isLoadingContacts {
                feedService.startInitialLoad()
            }
        }
        .sheet(item: $composeContext) { ctx in
            ComposeView(onDismiss: { composeContext = nil }, replyTo: ctx.replyTo, quoteTo: ctx.quoteTo, initialContent: ctx.initialContent, restoredDraftId: ctx.draftId, restoredMedia: ctx.media, targetRelays: ctx.targetRelays)
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .sheet(item: $modeComposer) { composer in
            Group {
                switch composer {
                case .divine:
                    DivineComposeView(onDismiss: { modeComposer = nil })
                case .article:
                    LongFormComposeView(flavor: .article, onDismiss: { modeComposer = nil })
                case .recipe:
                    LongFormComposeView(flavor: .recipe, onDismiss: { modeComposer = nil })
                case .listing:
                    MarketplaceSellView(onDismiss: { modeComposer = nil })
                case .poll:
                    PollComposeView(onDismiss: { modeComposer = nil })
                }
            }
            .environmentObject(nostrService)
            .environmentObject(configService)
        }
        #if !os(iOS)
        // iOS reopens the composer from SceneDelegate, over any open sheet.
        // Delivered on the next main-queue turn: @Published sends before the
        // value is stored, and consumeEditRequest reads the stored value.
        .onReceive(PendingPostManager.shared.$editRequest.map { $0?.id }.removeDuplicates()
            .receive(on: DispatchQueue.main)) { _ in consumeEditRequest() }
        // Edit tapped on another tab: MenuBarView switches to Feed, and the
        // request is waiting when this view appears (onChange won't fire).
        .onAppear { consumeEditRequest() }
        #endif
        .sheet(isPresented: $showingDashboard) {
            FeedDashboardView(
                onOpenFeed: { mode in
                    showingDashboard = false
                    FeedDashboardStore.openOnFollowing(mode)
                },
                onDismiss: { showingDashboard = false }
            )
        }
        .sheet(isPresented: $showingFeedMenuEditor) {
            FeedMenuEditor(onDismiss: { showingFeedMenuEditor = false })
                #if os(macOS)
                .frame(minWidth: 360, minHeight: 520)
                #endif
        }
        .sheet(item: Binding<IdentifiableString?>(
            get: { showingNoteId.map { IdentifiableString(id: $0) } },
            set: { showingNoteId = $0?.id }
        )) { noteId in
            NoteDetailViewWrapper(noteId: noteId.id, onDismiss: { showingNoteId = nil })
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .overlay { FillYourFeedOverlay() }
        .sheet(item: $showingProfileKey) { p in
            ProfileView(pubkey: p.id, onDismiss: { showingProfileKey = nil })
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        .mediaViewer(item: $showingMediaUrl, namespace: mediaZoom)
        .sheet(item: $showingArticle) { route in
            // In a stack so a comment under the article can open as a note.
            NavigationStack {
                ArticleReaderView(note: route.note)
            }
                .environmentObject(nostrService)
                // A Mac sheet sizes to its content; on iPhone a 520pt minimum
                // is wider than the screen, so the reader drew off both edges.
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 480)
                #endif
        }
        .sheet(item: $gridMediaViewer) { route in
            ZStack {
                Color.black
                    .opacity(max(0.1, 1.0 - (abs(galleryDragOffset.height) / 500.0)))
                    .ignoresSafeArea()
                
                MediaPagerView(items: route.notes.map { $0.id }, selection: $selectedGridMediaNoteId, enableKeyboardNavigation: true, showsPositionBar: false) { noteId in
                    if let note = route.notes.first(where: { $0.id == noteId }), let firstMediaURL = note.mediaURLs.first {
                        FeedMediaViewer(url: firstMediaURL, enableDragDismiss: false, isOnScreen: noteId == selectedGridMediaNoteId,
                                        onDismiss: { gridMediaViewer = nil })
                            #if os(iOS)
                            .transition(.opacity.animation(Motion.media))
                            #endif
                    }
                }
                .offset(y: galleryDragOffset.height)
                .scaleEffect(max(0.8, 1.0 - (abs(galleryDragOffset.height) / 1000.0)))
                .gesture(
                    DragGesture()
                        .onChanged { gesture in
                            if abs(gesture.translation.height) > abs(gesture.translation.width) || galleryDragOffset.height != 0 {
                                galleryDragOffset = CGSize(width: 0, height: gesture.translation.height)
                            }
                        }
                        .onEnded { gesture in
                            // Down closes; up opens the note that posted it. A close
                            // leaves the photo where the finger let go, so the sheet
                            // carries it down in one move (reset on the next open).
                            if galleryDragOffset.height > 120 {
                                withAnimation(Motion.dismiss) { gridMediaViewer = nil }
                            } else if galleryDragOffset.height < -120 {
                                openGridMediaNote()
                            } else {
                                withAnimation(Motion.snapBack) {
                                    galleryDragOffset = .zero
                                }
                            }
                        }
                )
                VStack {
                    Spacer()
                    MediaViewerNoteGrabber(title: "Note") { openGridMediaNote() }
                        .padding(.bottom, 34)
                        .opacity(max(0, 1.0 - (abs(galleryDragOffset.height) / 100.0)))
                }
            }
            .ignoresSafeArea()
            // The Mac and an iPad keyboard: ↑ is the swipe up.
            .onKeyPress(.upArrow) {
                openGridMediaNote()
                return .handled
            }
            .onDisappear {
                selectedGridMediaNoteId = nil
            }
        }
        .alert(String(localized: "feed.alert.sensitiveContent.title"), isPresented: $showingGlobalEveryoneWarning) {
            Button(String(localized: "feed.alert.sensitiveContent.proceed"), role: .destructive) {
                setGlobalShowsEveryone(true)
            }
            Button(String(localized: "feed.alert.sensitiveContent.cancel"), role: .cancel) {}
        } message: {
            Text("Everyone shows posts from people outside your Web of Trust, unfiltered. Expect spam and sensitive content.")
        }
        .onChange(of: configService.config.globalShowsEveryone) { _, _ in reloadForTrustScope() }
        .sheet(isPresented: $showingTrustLock) {
            TrustScopeLockSheet(followCount: feedService.trustLockFollowCount)
        }
        .sheet(item: $selectedListing) { listing in
            MarketplaceListingSheet(listing: listing, onOpenProfile: { showingProfileKey = IdentifiableString(id: $0) })
                .environmentObject(nostrService)
        }
        .sheet(item: $playingStream) { stream in
            LiveStreamPlayerView(stream: stream, onBlocked: { pubkey in
                liveService.removeStreams(byHost: pubkey)
            })
            .environmentObject(nostrService)
            .environmentObject(configService)
        }
    }

    #if !os(iOS)
    /// Opens the composer for a post whose Edit was tapped on the countdown
    /// pill, once (PendingPostManager.editRequest).
    func consumeEditRequest() {
        guard let req = pendingManager.editRequest else { return }
        composeContext = ComposeContext(replyTo: req.replyTo, quoteTo: req.quoteTo, initialContent: req.content, draftId: req.draftId, media: req.media, targetRelays: req.targetRelays)
        pendingManager.editRequest = nil
    }
    #endif
}
