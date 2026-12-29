import SwiftUI

extension VaultView {

    // MARK: - List Content Dispatch

    @ViewBuilder
    var listContent: some View {
        // The reader sits inside each platform's ScrollView, so one copy serves
        // the iOS, wide-mac and compact-mac layouts.
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                Color.clear.frame(height: 0).id(Self.listTopAnchor)
                // The Vault list draws its own row; every other page but Media here.
                if showsAccountRowOnTop && viewMode != .activity {
                    accountChipRow
                        .padding(.bottom, 10)
                }
                Group {
                    if isSearchActive {
                        vaultSearchResults
                    } else if viewMode == .activity {
                        activityList
                    } else if viewMode == .notes {
                        notesList
                    } else if viewMode == .likes {
                        likesList
                    } else if viewMode == .zaps {
                        zapsList
                    } else if viewMode == .bookmarks {
                        BookmarksView()
                    } else if viewMode == .followers {
                        followersList
                    }
                }
                .animation(.none, value: viewMode)
                .id("\(viewMode)-\(isSearchActive)")
            }
            // The account pictures sit close under the top bar.
            .padding(.top, showsAccountRowOnTop ? 4 : 16)
            .padding(.bottom, 16)
            .contentShape(Rectangle())
            // onAppear covers a tap that mounted this tab; onReceive, one that
            // arrived while it was already on screen.
            .onAppear { consumeRelayFocus(proxy: proxy) }
            // Left the Vault: a notification's wait for its line ends (V-A6).
            .onDisappear { focusTask?.cancel() }
            // Another account's chip picked: a new page reads what it needs.
            .onChange(of: viewMode) { _, _ in vaultPageChanged() }
            // Another account or All picked: its list starts at the top, not
            // at the old list's offset over different rows (Logen 2026-11-14).
            .onChange(of: accountChip) { _, _ in proxy.scrollTo(Self.listTopAnchor, anchor: .top) }
            .onReceive(AccountUnreadStore.shared.$state.removeDuplicates().debounce(for: .seconds(1), scheduler: RunLoop.main)) { state in
                // Something came in for an account on show: top it up.
                if viewMode != .activity && viewMode != .media && shownAccountsGotNews(state) { loadOtherAccountPages() }
            }
            // A block or mute: lines that now hide must go, so read anew
            // rather than top up.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
                rereadOtherAccounts()
            }
            .onReceive(NotificationCenter.default.publisher(for: MuteListStore.settled)) { _ in
                rereadOtherAccounts()
            }
            .task(id: followersOwnerHex) { await pollFollowers() }
            // On every page, not only the Vault list: a post opened from Notes,
            // Likes or Zaps can switch account, and the chip, the other
            // accounts' reads and any read in flight belong to the one left.
            .onChange(of: followersOwnerHex) { old, new in activeAccountChanged(from: old, to: new) }
            // Every other account's lines are held before a chip is tapped.
            .onAppear { readOtherAccountsAhead() }
            .onChange(of: vaultAccountHexes) { _, _ in readOtherAccountsAhead() }
            // The relay drops blocked followers from the ledger it serves;
            // re-read now rather than at the next minute's poll.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
                refreshFollowers()
            }
            .onReceive(NotificationCenter.default.publisher(for: .havenFocusRelayEvent)) { _ in
                consumeRelayFocus(proxy: proxy)
            }
        }
    }

    // MARK: - nostr: links

    /// Opens a `nostr:` link tapped inside note text. One definition for every
    /// list in this tab — the notes list used to be missing `naddr1`, so tapping
    /// a quoted article there fell through to the system and did nothing.
    var nostrLinkAction: OpenURLAction {
        OpenURLAction { url in
            if HashtagLink.tag(from: url) != nil {
                inheritedOpenURL(url)
                return .handled
            }
            guard url.scheme == "nostr" else { return InAppBrowser.route(url) }
            if GroupLinkTap.open(url) { return .handled }
            let id = url.absoluteString.replacingOccurrences(of: "nostr:", with: "")
            if id.hasPrefix("npub1") || id.hasPrefix("nprofile1") {
                if let pubkey = QuoteReference.profilePubkey(fromBech32: id) {
                    self.showingProfilePubkey = pubkey
                }
                return .handled
            }
            if id.hasPrefix("note1") || id.hasPrefix("nevent1") || id.hasPrefix("naddr1") {
                self.openNote(id)
                return .handled
            }
            return .systemAction
        }
    }

    // MARK: - Notes List

    /// The empty list's headline for the scope the Vault menu picked.
    var emptyNotesTitle: String {
        switch noteScope {
        case .notes: return "No notes found"
        case .articles: return recipesOnly ? "No recipes found" : "No articles found"
        case .highlights: return "No highlights found"
        }
    }

    /// Articles and highlights are rare: an empty list usually means none
    /// were published, not that a filter hid them.
    var emptyNotesHint: String {
        switch noteScope {
        case .notes: return "Try changing your filter settings"
        case .articles: return recipesOnly ? "Recipes are articles tagged zapcooking or nostrcooking" : "Long-form posts you write or are tagged in land here"
        case .highlights: return "Highlights you make or that quote you land here"
        }
    }

    var notesList: some View {
        let isLoading = VaultLoadingRule.showsLoading(isBooting: relayManager.isBooting, hasLoadedOnce: notesHasLoadedOnce,
                                                      isFetching: nostrService.isFetching, fetchSettledOnce: vaultFetchSettled)
        return Group {
            if displayNotes.isEmpty && isLoading {
                VStack(spacing: 32) {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(Color.havenPurple)

                        VStack(spacing: 8) {
                            Text(relayManager.isBooting ? relayManager.bootStatusMessage.isEmpty ? "Starting relay..." : relayManager.bootStatusMessage : "Loading notes...")
                                .font(.appSystem(size: 18, weight: .bold, design: .default))
                                .tracking(0.3)
                            Text("This may take a moment")
                                .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary.opacity(0.6))
                                .tracking(0.5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else if displayNotes.isEmpty {
                VStack(spacing: 24) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.appSystem(size: 48, weight: .thin))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [Color.accentText, Color.havenPurpleLight]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    VStack(spacing: 8) {
                        Text(emptyNotesTitle)
                            .font(.appSystem(size: 18, weight: .bold, design: .default))
                            .tracking(0.2)

                        Text(emptyNotesHint)
                            .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                            .foregroundColor(.secondary)
                            .tracking(0.3)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else {
                let whitelisted = configService.whitelistedHexPubkeys
                // Every account the chips show: their own posts carry the bar.
                let owners = pageOwners
                LazyVStack(spacing: 12) {
                    ForEach(displayNotes) { event in
                        let showEngagement = owners.contains(event.pubkey.lowercased()) || whitelisted.contains(event.pubkey)
                        pageNoteLink(event) {
                            NoteRow(
                                event: event,
                                reactors: showEngagement ? reactionMap[event.id] : nil,
                                reactionEmojis: showEngagement ? reactionEmojiMap[event.id] : nil,
                                latestReactionDate: showEngagement ? latestReactionDates[event.id] : nil,
                                zappers: showEngagement ? zapMap[event.id] : nil,
                                zapReceipts: showEngagement ? zapReceiptMap[event.id] ?? [] : [],
                                reposterPubkeys: showEngagement ? repostMap[event.id] : nil,
                                quoterPubkeys: showEngagement ? quoteMap[event.id] : nil,
                                isOtherAccountRow: pageNoteAccount[event.id] != nil
                            )
                            .relayFocusOutline(focusedEventId == event.id)
                            // Likes and Zaps rows carry this same inset; Notes rows
                            // were flush to the pane edges, the one filter that read
                            // differently from the other two. Uncarded drops it.
                            .postListRow(inset: 16, gap: 12)
                        }
                        .onAppear { loadMoreIfLast(event) }
                    }
                }
                .environment(\.openURL, nostrLinkAction)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Likes List

    var likesList: some View {
        let isFetching = nostrService.isFetching || relayManager.isBooting
        // Keep showing the loading view until we've either populated content
        // (likesHasLoadedOnce) or settled into a confirmed-empty state.
        let showLoading = displayLikedNotes.isEmpty
            && !likesHasLoadedOnce
            && (isFetching || !likesInitialSettled)
        return Group {
            if showLoading {
                VStack(spacing: 32) {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(Color.havenPurple)
                        VStack(spacing: 8) {
                            Text("Loading likes...")
                                .font(.appSystem(size: 18, weight: .bold, design: .default))
                                .tracking(0.3)
                            Text("This may take a moment")
                                .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary.opacity(0.6))
                                .tracking(0.5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else if displayLikedNotes.isEmpty {
                VStack(spacing: 24) {
                    Image(systemName: likesFilter != .myLikes ? "heart.slash" : "heart")
                        .font(.appSystem(size: 48, weight: .thin))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.red, .pink]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    VStack(spacing: 8) {
                        Text(likesFilter != .myLikes ? "No reactions yet" : "No liked posts")
                            .font(.appSystem(size: 18, weight: .bold, design: .default))
                            .tracking(0.2)
                        Text(likesFilter != .myLikes ? "Reactions on these notes will appear here" : "Posts you've liked will appear here")
                            .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                            .foregroundColor(.secondary)
                            .tracking(0.3)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(displayLikedNotes) { event in
                        // Reactions render inside the card's engagement bar, below
                        // the post — same as the Notes filter. They used to sit in a
                        // separate row above the card here, so the same information
                        // appeared on opposite sides of the post depending on which
                        // filter you were looking at.
                        let rowReactors = likesFilter != .myLikes ? reactionMap[event.id] : nil
                        let rowReactionDate = likesFilter != .myLikes ? latestReactionDates[event.id] : nil
                        VStack(alignment: .leading, spacing: 0) {
                            pageNoteLink(event) {
                                NoteRow(event: event, truncate: true, reactors: rowReactors,
                                        reactionEmojis: likesFilter != .myLikes ? reactionEmojiMap[event.id] : nil,
                                        latestReactionDate: rowReactionDate,
                                        isOtherAccountRow: pageNoteAccount[event.id] != nil)
                                    .relayFocusOutline(focusedEventId == event.id)
                                    .postListRow(inset: 16, gap: 12)
                            }
                            .onAppear {
                                if event.id == displayLikedNotes.last?.id {
                                    loadMoreItems()
                                }
                            }
                        }
                    }
                }
                .environment(\.openURL, nostrLinkAction)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Zaps List

    var zapsList: some View {
        // Settle-driven loading: never gate the spinner on isFetching (which is
        // ~always true here while the feed/relay fetches), or the Zaps view spins
        // forever when there are no zaps yet. Show the spinner only until the
        // initial settle completes (bounded ~6s, see updateZapsSettleState).
        // The wallet's history can outlast that settle (one NWC call can take
        // 15s), so "Given" keeps spinning while it is still being read.
        let showLoading = displayZappedNotes.isEmpty
            && ((!zapsHasLoadedOnce && !zapsInitialSettled)
                || (zapsFilter == .myZaps && walletGivenLoading))
        return Group {
            if showLoading {
                VStack(spacing: 32) {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(Color.havenPurple)
                        VStack(spacing: 8) {
                            Text("Loading zaps...")
                                .font(.appSystem(size: 18, weight: .bold, design: .default))
                                .tracking(0.3)
                            Text("This may take a moment")
                                .font(.appSystem(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary.opacity(0.6))
                                .tracking(0.5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else if displayZappedNotes.isEmpty {
                VStack(spacing: 24) {
                    Image(systemName: zapsFilter != .myZaps ? "bolt.slash" : "bolt")
                        .font(.appSystem(size: 48, weight: .thin))
                        .foregroundStyle(
                            LinearGradient(
                                gradient: Gradient(colors: [.orange, .yellow]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    VStack(spacing: 8) {
                        Text(zapsFilter != .myZaps ? "No zaps yet" : "No zapped posts")
                            .font(.appSystem(size: 18, weight: .bold, design: .default))
                            .tracking(0.2)
                        Text(zapsFilter != .myZaps ? "Zaps on these notes will appear here" : "Posts you've zapped will appear here")
                            .font(.appSystem(size: 13, weight: .regular, design: .monospaced))
                            .foregroundColor(.secondary)
                            .tracking(0.3)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.platformWindowBackground)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(displayZappedNotes) { event in
                        // Same unification as the Likes filter — zaps belong in the
                        // card's engagement bar under the post, not in a row above it.
                        let rowZappers = zapMap[event.id]
                        VStack(alignment: .leading, spacing: 0) {
                            pageNoteLink(event) {
                                NoteRow(event: event, truncate: true, zappers: rowZappers,
                                        zapReceipts: zapReceiptMap[event.id] ?? [],
                                        isOtherAccountRow: pageNoteAccount[event.id] != nil)
                                    .relayFocusOutline(focusedEventId == event.id)
                                    .postListRow(inset: 16, gap: 12)
                            }
                            .onAppear {
                                if event.id == displayZappedNotes.last?.id {
                                    loadMoreItems()
                                }
                            }
                        }
                    }
                }
                .environment(\.openURL, nostrLinkAction)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Notification focus

/// Where a tapped notification should land inside the Relay tab.
struct RelayFocusRequest {
    let type: String
    let eventId: String
    /// The post a like, repost or zap is about, from the copy the
    /// notification carried: finds its folded Vault line before the event
    /// itself is in the store.
    var targetId: String? = nil
    /// Who the event is from, from that copy: picks Outside your web.
    var author: String? = nil

    /// An in-app pill tap: Vault › Vault at the top, no line to find.
    static let vaultTop = "vaultTop"
}

/// Parks a notification's target until the Relay tab can scroll to it. The tab
/// is created lazily, so a tap on a cold launch (or before the tab was ever
/// opened) posts before anything is listening; parking is what lets the tab
/// pick the target up as it mounts.
@MainActor
enum RelayFocus {
    static var pending: RelayFocusRequest?

    static func request(type: String, eventId: String, targetId: String? = nil, author: String? = nil) {
        pending = RelayFocusRequest(type: type, eventId: eventId, targetId: targetId, author: author)
        NotificationCenter.default.post(name: .havenFocusRelayEvent, object: nil)
    }
}

extension VaultView {

    /// Lands a tapped notification in the Vault tab. A reply, mention, quote,
    /// like, repost or zap lands on its line in Vault › Vault first
    /// (`focusVaultLine`); without one, and for the rest, `landOnRelayList`.
    func consumeRelayFocus(proxy: ScrollViewProxy) {
        guard let request = RelayFocus.pending else { return }
        RelayFocus.pending = nil

        navigationPath = NavigationPath()
        showingNoteId = nil
        closeVaultSearch()
        if request.type == RelayFocusRequest.vaultTop {
            focusTask?.cancel()
            viewMode = .activity
            activityFilter = .all
            // After the list rebuilds for the page switch.
            DispatchQueue.main.async { proxy.scrollTo(Self.listTopAnchor, anchor: .top) }
            return
        }
        // The Mac without the one-Vault fold has no Vault list.
        if vaultTabHostsMedia && VaultActivityFocus.opensVaultLine(type: request.type) {
            focusVaultLine(request, proxy: proxy)
        } else {
            landOnRelayList(request, proxy: proxy)
        }
    }

    /// Switches to the filter that holds the notification's event, scrolls to
    /// it and outlines it. Falls back to opening the post when it never shows
    /// up in the list (older than the loaded page), so a tap always lands on it.
    func landOnRelayList(_ request: RelayFocusRequest, proxy: ScrollViewProxy) {
        // A follower alert lands on the Followers list; there is no event to find.
        if request.type == "followers" {
            viewMode = .followers
            followersFilter = .inWeb
            return
        }
        switch request.type {
        case "reaction" where !configService.config.zapsOnlyMode:
            viewMode = .likes
            likesFilter = .onMyNotes
        case "zap":
            viewMode = .zaps
            zapsFilter = .onMyNotes
        default:
            // A reply from outside your network isn't listed under All: it
            // is on the Vault page's "Outside your web" (the pill's ···).
            if vaultTabHostsMedia,
               let author = nostrService.events.first(where: { $0.id == request.eventId })?.pubkey,
               ContentFilter.isOutside(author: author, owner: nostrService.activeHexPubkey,
                                       whitelist: configService.whitelistedHexPubkeys,
                                       trusted: FeedService.shared.relayTabTrustedPubkeys()) {
                viewMode = .activity
                activityFilter = .outside
                break
            }
            viewMode = .notes
            // Notes in the Vault tab leave out articles and highlights; land
            // on the list that holds the target.
            switch nostrService.events.first(where: { $0.id == request.eventId })?.kind {
            case VaultNoteScope.articleKind?: noteScope = .articles
            case VaultNoteScope.highlightKind?: noteScope = .highlights
            default: noteScope = .notes
            }
            recipesOnly = false
            // The Mac has no Vault page: its Notes header keeps Outside in ···.
            if let author = nostrService.events.first(where: { $0.id == request.eventId })?.pubkey,
               ContentFilter.isOutside(author: author, owner: nostrService.activeHexPubkey,
                                       whitelist: configService.whitelistedHexPubkeys,
                                       trusted: FeedService.shared.relayTabTrustedPubkeys()) {
                contentFilter = .outside
            } else {
                contentFilter = .all
            }
        }

        focusTask?.cancel()
        let wait = VaultFocusWait(page: viewMode, account: followersOwnerHex)
        // Moved on (another page, account or note): the wait ends (V-A6).
        let holds = { wait.holds(page: viewMode, account: followersOwnerHex,
                                 openedSomething: !navigationPath.isEmpty || showingNoteId != nil) }
        focusTask = Task { @MainActor in
            // The event can still be arriving from the relay and the display
            // lists rebuild on a debounce, so look for up to ~10 s.
            for _ in 0..<40 {
                if Task.isCancelled || !holds() { return }
                if let id = focusTargetId(for: request) {
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(Motion.moving(Motion.scrollJump)) { proxy.scrollTo(id, anchor: .center) }
                    focusedEventId = id
                    try? await Task.sleep(for: .seconds(3))
                    if focusedEventId == id {
                        withAnimation(Motion.fade) { focusedEventId = nil }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if Task.isCancelled || !holds() { return }
            openNote(fallbackNoteId(for: request))
        }
    }

    /// The notification's own event first, then what it points at — a
    /// reaction, zap receipt or repost is listed under the note it targets.
    /// NIP-25 puts the target in the last `e` tag, hence reversed.
    func focusCandidates(for request: RelayFocusRequest) -> [String] {
        var ids = [request.eventId]
        if let event = nostrService.events.first(where: { $0.id == request.eventId }) {
            ids += event.tags
                .filter { $0.count >= 2 && $0[0] == "e" }
                .map { $0[1] }
                .reversed()
        }
        return ids
    }

    /// The post to open when the event never showed up in the list. A reply
    /// or mention opens on itself: the thread view puts it at the top with the
    /// post it answers scrollable above. Opening what it points at (your post)
    /// landed on your post with the reply out of sight below it. A reaction,
    /// zap or repost opens the post it targets, since it has no body of its own.
    private func fallbackNoteId(for request: RelayFocusRequest) -> String {
        switch request.type {
        case "reply", "mention", "quote":
            return request.eventId
        default:
            return focusCandidates(for: request).dropFirst().first ?? request.eventId
        }
    }

        private func focusTargetId(for request: RelayFocusRequest) -> String? {
        if viewMode == .activity {
            let lineIds = Set(displayActivity.map(\.id))
            return focusCandidates(for: request).first(where: lineIds.contains)
        }
        let shown: [NostrEvent]
        switch viewMode {
        case .likes: shown = displayLikedNotes
        case .zaps: shown = displayZappedNotes
        default: shown = displayNotes
        }
        let shownIds = Set(shown.map(\.id))
        return focusCandidates(for: request).first(where: shownIds.contains)
    }
}

extension VaultView {
    /// The last Notes row showing raises the cap on how many are listed. Without
    /// it the list stopped at 100 notes (50 after a filter change): older ones
    /// kept loading from the relay underneath but were never shown.
    func loadMoreIfLast(_ event: NostrEvent) {
        if event.id == displayNotes.last?.id { loadMoreItems() }
    }
}

extension View {
    /// Outlines the row a notification tap landed on. Same radius as `NoteRow`'s card.
    func relayFocusOutline(_ isFocused: Bool) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.havenPurple, lineWidth: 2)
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(false)
        )
    }
}
