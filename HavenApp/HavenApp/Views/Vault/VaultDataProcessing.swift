import Combine
import SwiftUI

extension VaultView {
    /// The first Vault rows of this launch got their startup mark.
    @MainActor static var firstRowsMarked = false


    // MARK: - Background Processing

    /// A request to show the notes list. The object, when there is one, is the
    /// Vault tab's scope (Notes, Articles, Highlights); anything else is Notes.
    func openNotes(_ note: Notification) {
        let scope = note.object as? VaultNoteScope ?? .notes
        withAnimation(Motion.toggle) {
            viewMode = .notes
            noteScope = scope
            if scope != .articles { recipesOnly = false }
        }
    }

    /// The kinds the Notes entry lists: all of the relay tab's note kinds,
    /// less articles and highlights in the Vault tab.
    var notesListKinds: Set<Int> {
        VaultNoteScope.notes.kinds(from: NostrService.relayTabNoteKinds, split: vaultTabHostsMedia)
    }

    /// The web of trust landing or changing size: the list judges by the web
    /// held in memory (V-A9, `listTrustedPubkeys`), so it redraws then.
    var webArrivals: AnyPublisher<Int, Never> {
        FeedService.shared.$wotPubkeys.map(\.count).removeDuplicates().dropFirst().eraseToAnyPublisher()
    }

    func scheduleUpdateDisplayData() {
        updateTask?.cancel()
        updateGeneration += 1
        let gen = updateGeneration
        // The launch's first rows don't wait (startup, Logen 2026-11-14:
        // rows < 0.5 s): nothing is on screen to churn yet.
        let debounce = VaultFirstRows.debounceNanos(firstRowsShown: Self.firstRowsMarked)
        updateTask = Task { @MainActor in
            // Debounce: wait 150ms so rapid-fire triggers coalesce into one update
            if debounce > 0 { try? await Task.sleep(nanoseconds: debounce) }
            guard !Task.isCancelled, gen == updateGeneration else { return }
            updateDisplayData()
        }
    }

    // MARK: - New Event Notification Tracking

    /// Snapshot current event kind counts as the notification baseline.
    /// Called after initial data settles and when the user views a tab.
    func establishNotificationBaseline() {
        var counts: [Int: Int] = [:]
        for event in nostrService.events {
            counts[event.kind, default: 0] += 1
        }
        notificationBaseline = counts
        hasEstablishedNotificationBaseline = true
    }

    /// The list in sight, for the new-activity dots. Nil while the Vault tab
    /// shows Media, Articles or Highlights: none of the dotted lists is on
    /// screen then.
    var watchedMode: ViewMode? {
        if vaultTabHostsMedia && vaultShowsMedia { return nil }
        if viewMode == .notes && noteScope != .notes { return nil }
        return viewMode
    }

    /// The Vault tab mode on screen, for the tab's red dot. Nil while another
    /// tab shows, and while a tap in is still on its way to the new list.
    var modeInSight: VaultMode? {
        guard vaultTabHostsMedia, vaultSection.isOnScreen, !vaultSection.opensNewActivity else { return nil }
        // The Emoji page covers both halves: no dotted list is in sight.
        if vaultSection.showsEmoji { return nil }
        return vaultShowsMedia ? .media : vaultMode
    }

    /// Tapped into the Vault tab while it had a red dot: open the first list,
    /// in menu order, that the dot is for, unless the one showing has news too.
    func openNewActivity() {
        defer { vaultSection.opensNewActivity = false }
        let news = relayManager.newActivityModes
        let showing: VaultMode = vaultShowsMedia ? .media : vaultMode
        // "Vault" lists everything, so whatever lit the dot is already on it.
        guard showing != .activity, !news.contains(showing),
              let target = VaultMode.allCases.first(where: news.contains) else { return }
        withAnimation(Motion.toggle) {
            switch target {
            case .activity: viewMode = .activity
            case .notes, .articles, .highlights:
                viewMode = .notes
                noteScope = target == .articles ? .articles : target == .highlights ? .highlights : .notes
                if target != .articles { recipesOnly = false }
            case .likes: viewMode = .likes
            case .zaps: viewMode = .zaps
            case .bookmarks: viewMode = .bookmarks
            case .followers: viewMode = .followers
            case .media, .emoji: break
            }
            VaultSection.shared.showsMedia = false
        }
        if target == .likes { fetchMissingLikedNotes() }
    }

    /// Check if new events arrived for categories the user isn't currently viewing.
    func checkForNewNotifications() {
        guard hasEstablishedNotificationBaseline else { return }

        var counts: [Int: Int] = [:]
        for event in nostrService.events {
            counts[event.kind, default: 0] += 1
        }

        // Notes: the kinds the Notes list shows (the Vault tab lists articles
        // and highlights apart, and they get no dot).
        // "Vault" shows every list's news as it arrives.
        if watchedMode == .activity { return }

        let noteKinds = notesListKinds
        let noteCount = noteKinds.reduce(0) { $0 + (counts[$1] ?? 0) }
        let baselineNotes = noteKinds.reduce(0) { $0 + (notificationBaseline[$1] ?? 0) }
        if noteCount > baselineNotes && watchedMode != .notes {
            withAnimation(Motion.fade) { hasNewNotes = true }
        }

        // Likes: kind 7 — suppressed in Zaps Only mode (likes are hidden from the UI)
        if !configService.config.zapsOnlyMode
            && (counts[7] ?? 0) > (notificationBaseline[7] ?? 0) && watchedMode != .likes {
            withAnimation(Motion.fade) { hasNewLikes = true }
        }

        // Zaps: kind 9735
        if (counts[9735] ?? 0) > (notificationBaseline[9735] ?? 0) && watchedMode != .zaps {
            withAnimation(Motion.fade) { hasNewZaps = true }
        }
    }

    /// Clear the notification flag for the given tab and update its baseline.
    func markTabViewed(_ mode: ViewMode) {
        let events = nostrService.events
        switch mode {
        case .activity:
            for listed in [ViewMode.notes, .likes, .zaps, .followers] { markTabViewed(listed) }
        case .notes:
            if hasNewNotes {
                withAnimation(Motion.fade) { hasNewNotes = false }
            }
            for kind in notesListKinds {
                notificationBaseline[kind] = events.filter { $0.kind == kind }.count
            }
        case .likes:
            if hasNewLikes {
                withAnimation(Motion.fade) { hasNewLikes = false }
            }
            notificationBaseline[7] = events.filter { $0.kind == 7 }.count
        case .zaps:
            if hasNewZaps {
                withAnimation(Motion.fade) { hasNewZaps = false }
            }
            notificationBaseline[9735] = events.filter { $0.kind == 9735 }.count
        case .followers:
            markFollowersSeen()
        case .media, .bookmarks:
            break
        }
    }

    /// Flips `likesInitialSettled` to true once fetching has been quiet for ~1.5s
    /// while in likes mode. Lets the empty state appear without flashing the
    /// spinner on every transient `isFetching` toggle.
    func updateLikesSettleState() {
        likesSettleTask?.cancel()
        let busy = nostrService.isFetching || relayManager.isBooting
        if busy {
            likesInitialSettled = false
            // Fallback: settle after 5s even if still fetching, so the
            // spinner doesn't stay forever when a relay never sends EOSE.
            likesSettleTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                likesInitialSettled = true
            }
            return
        }
        likesSettleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            if !(nostrService.isFetching || relayManager.isBooting) {
                likesInitialSettled = true
            }
        }
    }

    func updateZapsSettleState() {
        // Already settled, or a settle run is already in flight. Crucially we do
        // NOT cancel/restart on every isFetching toggle — that churn is exactly
        // what kept the spinner up forever (the fallback timer never fired).
        if zapsInitialSettled || zapsSettleTask != nil { return }
        zapsSettleTask = Task { @MainActor in
            let step: UInt64 = 500_000_000        // 0.5s poll
            let hardCap: UInt64 = 6_000_000_000   // settle within 6s no matter what
            let quietTarget: UInt64 = 1_000_000_000 // …or as soon as fetching is quiet for 1s
            var elapsed: UInt64 = 0
            var quiet: UInt64 = 0
            while elapsed < hardCap {
                try? await Task.sleep(nanoseconds: step)
                if Task.isCancelled { zapsSettleTask = nil; return }
                elapsed += step
                if nostrService.isFetching || relayManager.isBooting || walletGivenLoading {
                    quiet = 0
                } else {
                    quiet += step
                    if quiet >= quietTarget { break }
                }
            }
            zapsInitialSettled = true
            zapsSettleTask = nil
        }
    }

    // MARK: - Update Display Data

    func updateDisplayData() {
        // Capture current state strongly for the background task
        let currentFilter = contentFilter
        let scopeKinds = noteScope.kinds(from: NostrService.relayTabNoteKinds, split: vaultTabHostsMedia)
        let currentRecipesOnly = noteScope == .articles && recipesOnly
        let owner = nostrService.activeHexPubkey
        // The accounts the chip shows (Logen 11-02): the pages build from all
        // of them, the Vault list keeps its own per-account lines.
        let me = owner.lowercased()
        let owners: Set<String> = viewMode == .activity ? [me] : pageOwners
        let currentEvents: [NostrEvent] = {
            guard owners != [me] else { return nostrService.events }
            var seen = Set<String>()
            var out: [NostrEvent] = []
            if owners.contains(me) { out = nostrService.events.filter { seen.insert($0.id).inserted } }
            for hex in owners.sorted() where hex != me {
                out += (otherAccountEvents[hex] ?? []).filter { seen.insert($0.id).inserted }
            }
            // The pages read events newest first.
            return out.sorted { $0.created_at > $1.created_at }
        }()
        let isOwn: (String) -> Bool = { owners.contains($0.lowercased()) }
        let accountFor: (NostrEvent, String?) -> String? = { event, giver in
            owners == [me] ? nil : VaultAccountChips.pageAccount(author: event.pubkey, tags: event.tags,
                                                                giver: giver, owners: owners, active: me)
        }
        let whitelist = configService.whitelistedHexPubkeys
        let blacklist = configService.activeAccountBlockedHexPubkeys
        let ownAccounts = configService.allAccountHexes
        let notifyOwn = configService.config.notifyOwnAccountTags
        let mutes = MuteListStore.shared.active
        let trusted = FeedService.shared.listTrustedPubkeys()

        #if DEBUG
        print("updateDisplayData: events=\(currentEvents.count) filter=\(currentFilter)")
        #endif
        let currentMode = viewMode
        let currentActivityFilter = activityFilter
        let zapsOnly = configService.config.zapsOnlyMode
        let currentLikesFilter = likesFilter
        let currentZapsFilter = zapsFilter
        let walletGiven = walletGivenNotes
        let walletGivenSats = walletGivenAmounts
        let walletGivenAt = walletGivenTimes
        let locallyZapped = FeedService.shared.zappedEventIds
        let currentMaxDisplayed = maxDisplayedItems
        let gen = updateGeneration
        let follows = currentMode == .activity
            ? (followerSnapshot?.current.filter(\.isNews).map { (pubkey: $0.pubkey, at: $0.followedAt) } ?? [])
            : []

        Task.detached(priority: .userInitiated) {
            if currentMode == .activity {
                // MARK: - Vault (everything that came in)
                // Muted words, hashtags and threads: the mentions and replies,
                // and the likes and zaps on a muted thread.
                let events = currentEvents.filter { $0.pubkey == owner || !mutes.hides(id: $0.id, content: $0.content, tags: $0.tags) }.map {
                    VaultActivity.Event(note: $0)
                }
                let isBlocked: (String) -> Bool = {
                    blacklist.contains($0) || NotificationPolicy.hidesOwnAccountTag(
                        author: $0, recipient: owner, accounts: ownAccounts, notify: notifyOwn)
                }
                let isOutside: (String) -> Bool = {
                    ContentFilter.isOutside(author: $0, owner: owner, whitelist: whitelist, trusted: trusted)
                }
                let lines = VaultActivity.build(
                    events: events,
                    owner: owner,
                    noteKinds: Set(NostrService.relayTabNoteKinds),
                    follows: follows,
                    isBlocked: isBlocked,
                    isOutside: isOutside,
                    outsideOnly: currentActivityFilter == .outside,
                    foldsOutsideLikes: true
                )
                // Filtered before the page cap, so a page of likes doesn't
                // hide the mentions behind it.
                let shown = Array(lines.lazy
                    .filter { currentActivityFilter.includes($0.kind) && !(zapsOnly && $0.kind == .reaction) }
                    .prefix(currentMaxDisplayed))
                let missingProfiles = Array(Set(shown.flatMap { $0.actors.prefix(5) }))
                let have = Set(currentEvents.map(\.id))
                guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }
                // Held while a read is on: one swap per refresh (VaultView+ListSwap).
                guard await MainActor.run(body: { self.listSwapPublishes(owner: owner, eventCount: events.count) }) else { return }
                await MainActor.run {
                    if self.displayActivity != shown { self.displayActivity = shown }
                    if !shown.isEmpty, !Self.firstRowsMarked {
                        Self.firstRowsMarked = true
                        RelayProcessManager.shared.startupMark("vault rows shown")
                    }
                    self.activityHasLoadedOnce = true
                    self.displayPass &+= 1
                    self.nostrService.fetchMissingProfiles(for: missingProfiles)
                    // Likes, reposts and zaps on your notes not in memory:
                    // their notes, for the previews (VaultActivity.missingTargets).
                    ActivityTargetFetcher.shared.fetch(shown, have: have)
                }
            } else if currentMode == .likes {
                // MARK: - Likes Mode
                let noteKinds = NostrService.relayTabNoteKinds

                if currentLikesFilter == .myLikes {
                    // My Likes: notes I reacted to (kind 7 from me)
                    var myLikeDates: [String: Date] = [:]
                    var likedBy: [String: String] = [:]
                    for event in currentEvents where event.kind == 7 && isOwn(event.pubkey) {
                        if let targetId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1] {
                            likedBy[targetId] = event.pubkey.lowercased()
                            if let existing = myLikeDates[targetId] {
                                if event.createdAtDate > existing { myLikeDates[targetId] = event.createdAtDate }
                            } else {
                                myLikeDates[targetId] = event.createdAtDate
                            }
                        }
                    }
                    let myLikedNoteIds = Set(myLikeDates.keys)
                    let result = currentEvents
                        .filter { noteKinds.contains($0.kind) && myLikedNoteIds.contains($0.id) }
                        .sorted { (myLikeDates[$0.id] ?? Date.distantPast) > (myLikeDates[$1.id] ?? Date.distantPast) }

                    let accounts = Dictionary(result.compactMap { e in accountFor(e, likedBy[e.id]).map { (e.id, $0) } },
                                              uniquingKeysWith: { a, _ in a })
                    guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }
                    await MainActor.run {
                        let newDisplay = Array(result.prefix(self.maxDisplayedItems))
                        if self.displayLikedNotes.map({ $0.id }) != newDisplay.map({ $0.id }) {
                            self.displayLikedNotes = newDisplay
                        }
                        self.pageNoteAccount = accounts
                        if !self.reactionMap.isEmpty { self.reactionMap = [:] }
                        if !self.reactionEmojiMap.isEmpty { self.reactionEmojiMap = [:] }
                        if !newDisplay.isEmpty { self.likesHasLoadedOnce = true }
                        self.displayPass &+= 1
                    }
                } else {
                    // Incoming reactions: determine target note set based on filter
                    let targetNoteIds: Set<String>
                    switch currentLikesFilter {
                    case .onMyNotes:
                        targetNoteIds = Set(currentEvents.filter { isOwn($0.pubkey) && noteKinds.contains($0.kind) }.map { $0.id })
                    case .myLikes:
                        targetNoteIds = [] // handled above
                    }

                    // Build reaction map: noteId -> [(pubkey, emoji)] + track newest reaction time per note
                    var rxMap: [String: [(pubkey: String, emoji: String)]] = [:]
                    var rxEmojis: [String: [String: CustomEmoji]] = [:]
                    var latestReaction: [String: Date] = [:]
                    let excludeSelf = (currentLikesFilter == .onMyNotes)
                    for event in currentEvents where event.kind == 7 {
                        if excludeSelf && isOwn(event.pubkey) { continue }
                        if let targetId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" && targetNoteIds.contains($0[1]) })?[1] {
                            let emoji = event.content.isEmpty ? "+" : event.content
                            rxMap[targetId, default: []].append((pubkey: event.pubkey, emoji: emoji))
                            if let custom = CustomEmoji.forReaction(content: event.content, tags: event.tags) {
                                rxEmojis[targetId, default: [:]][custom.shortcode] = custom
                            }
                            let d = event.createdAtDate
                            if let existing = latestReaction[targetId] {
                                if d > existing { latestReaction[targetId] = d }
                            } else {
                                latestReaction[targetId] = d
                            }
                        }
                    }

                    let likedNoteIds = Set(rxMap.keys)
                    // Sort by newest reaction first, tiebreaking by note date
                    let result = currentEvents
                        .filter { noteKinds.contains($0.kind) && likedNoteIds.contains($0.id) }
                        .sorted {
                            let d0 = latestReaction[$0.id] ?? Date.distantPast
                            let d1 = latestReaction[$1.id] ?? Date.distantPast
                            if d0 == d1 { return $0.createdAtDate > $1.createdAtDate }
                            return d0 > d1
                        }

                    let finalRxMap = rxMap
                    let finalRxEmojis = rxEmojis
                    let finalReactionDates = latestReaction
                    let accounts = Dictionary(result.compactMap { e in accountFor(e, nil).map { (e.id, $0) } },
                                              uniquingKeysWith: { a, _ in a })
                    guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }
                    await MainActor.run {
                        let newDisplay = Array(result.prefix(self.maxDisplayedItems))
                        if self.displayLikedNotes.map({ $0.id }) != newDisplay.map({ $0.id }) {
                            self.displayLikedNotes = newDisplay
                        }
                        self.pageNoteAccount = accounts
                        self.reactionMap = finalRxMap
                        self.reactionEmojiMap = finalRxEmojis
                        self.latestReactionDates = finalReactionDates
                        if !newDisplay.isEmpty { self.likesHasLoadedOnce = true }
                        self.displayPass &+= 1
                    }
                }
            } else if currentMode == .zaps {
                // MARK: - Zaps Mode (cached parsing)
                let noteKinds = NostrService.relayTabNoteKinds
                let zapReceipts = currentEvents.filter { $0.kind == 9735 }
                // Both lists run newest zap first: a post moves to the top
                // when a zap on it comes in.
                let receiptTimes = Dictionary(zapReceipts.map { ($0.id, $0.created_at) }, uniquingKeysWith: { a, _ in a })

                // Parse all zap receipts, using cache for already-parsed ones
                let existingCache = await MainActor.run { self.zapReceiptCache }
                var newCacheEntries: [String: ParsedZapReceipt] = [:]
                var parsedReceipts: [(receiptId: String, parsed: ParsedZapReceipt)] = []
                parsedReceipts.reserveCapacity(zapReceipts.count)

                for receipt in zapReceipts {
                    if let cached = existingCache[receipt.id] {
                        parsedReceipts.append((receipt.id, cached))
                    } else {
                        guard let descJson = receipt.tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
                              let descData = descJson.data(using: .utf8),
                              let zapReq = try? JSONSerialization.jsonObject(with: descData) as? [String: Any],
                              let senderPubkey = zapReq["pubkey"] as? String else { continue }
                        // The note comes from the signed request, not the receipt: a forged
                        // receipt can wrap your real request and point it at another note.
                        let requestTargetId = (zapReq["tags"] as? [[String]])?.first(where: { $0.count >= 2 && $0[0] == "e" })?[1]
                        let targetId = requestTargetId ?? receipt.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1]
                        // The request's `amount` tag is optional (NIP-57); the paid invoice is not.
                        let amountSats = Int64(LiveChat.zapAmountSats(receiptTags: receipt.tags,
                                                                         requestTags: zapReq["tags"] as? [[String]] ?? []))
                        let parsed = ParsedZapReceipt(senderPubkey: senderPubkey, targetNoteId: targetId, amountSats: amountSats,
                                                      requestIsSigned: NostrEventVerifier.isValid(json: descJson))
                        newCacheEntries[receipt.id] = parsed
                        parsedReceipts.append((receipt.id, parsed))
                    }
                }

                if !newCacheEntries.isEmpty {
                    let entries = newCacheEntries
                    await MainActor.run {
                        for (key, value) in entries {
                            self.zapReceiptCache[key] = value
                        }
                    }
                }

                if currentZapsFilter == .myZaps {
                    // My Zaps: notes I zapped
                    var myZappedNoteIds = Set(parsedReceipts.compactMap { item -> String? in
                        guard isOwn(item.parsed.senderPubkey), item.parsed.requestIsSigned else { return nil }
                        return item.parsed.targetNoteId
                    })
                    // …and what this app recorded zapping from this phone.
                    // (This phone's records and wallet are the active account's.)
                    if owners.contains(me) { myZappedNoteIds.formUnion(locallyZapped.keys) }
                    // The wallet's history, then anything only a receipt on
                    // the relays or this app's own list knows about.
                    let ownWallet = owners.contains(me) ? walletGiven : []
                    var seen = Set(ownWallet.map(\.id))
                    var filtered = ownWallet
                    filtered += currentEvents.filter {
                        noteKinds.contains($0.kind) && myZappedNoteIds.contains($0.id) && seen.insert($0.id).inserted
                    }
                    var lastZapAt = walletGivenAt
                    var zappedBy: [String: String] = [:]
                    for item in parsedReceipts where isOwn(item.parsed.senderPubkey) && item.parsed.requestIsSigned {
                        guard let id = item.parsed.targetNoteId, let at = receiptTimes[item.receiptId] else { continue }
                        zappedBy[id] = item.parsed.senderPubkey.lowercased()
                        lastZapAt[id] = max(lastZapAt[id] ?? 0, at)
                    }
                    // A zap only this app recorded has no time: the post's own stands in.
                    filtered.sort { a, b in
                        let ta = lastZapAt[a.id] ?? a.created_at, tb = lastZapAt[b.id] ?? b.created_at
                        return ta != tb ? ta > tb : a.created_at > b.created_at
                    }
                    var givenMap: [String: [(pubkey: String, amount: Int64)]] = [:]
                    if owners.contains(me) {
                        for (id, sats) in locallyZapped where sats > 0 { givenMap[id] = [(pubkey: owner, amount: Int64(sats))] }
                        for (id, sats) in walletGivenSats { givenMap[id] = [(pubkey: owner, amount: sats)] }
                    }

                    // Immutable copies for the main-actor hop.
                    let result = filtered
                    let finalGivenMap = givenMap
                    let accounts = Dictionary(result.compactMap { e in accountFor(e, zappedBy[e.id] ?? me).map { (e.id, $0) } },
                                              uniquingKeysWith: { a, _ in a })

                    guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }
                    await MainActor.run {
                        let newDisplay = Array(result.prefix(self.maxDisplayedItems))
                        if self.displayZappedNotes.map({ $0.id }) != newDisplay.map({ $0.id }) {
                            self.displayZappedNotes = newDisplay
                        }
                        self.pageNoteAccount = accounts
                        self.zapMap = finalGivenMap
                        self.zapReceiptMap = [:]
                        if !newDisplay.isEmpty { self.zapsHasLoadedOnce = true }
                        self.displayPass &+= 1
                    }
                } else {
                    // Incoming zaps: determine target note set based on filter
                    let targetNoteIds: Set<String>
                    switch currentZapsFilter {
                    case .onMyNotes:
                        targetNoteIds = Set(currentEvents.filter { isOwn($0.pubkey) && noteKinds.contains($0.kind) }.map { $0.id })
                    case .myZaps:
                        targetNoteIds = [] // handled above
                    }

                    let excludeSelf = (currentZapsFilter == .onMyNotes)
                    let receiptById = Dictionary(zapReceipts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    let (zMap, lastZapAt, receipts) = VaultActivity.zapsOnPosts(
                        // Zaps between the accounts shown aren't "on your posts".
                        parsedReceipts.filter { !(excludeSelf && isOwn($0.parsed.senderPubkey)) }.map {
                            VaultActivity.Zap(sender: $0.parsed.senderPubkey, target: $0.parsed.targetNoteId,
                                              sats: $0.parsed.amountSats, at: receiptTimes[$0.receiptId] ?? 0,
                                              receipt: receiptById[$0.receiptId])
                        },
                        targets: targetNoteIds, owner: owner, excludeOwner: excludeSelf,
                        isBlocked: { blacklist.contains($0) })

                    let zappedNoteIds = Set(zMap.keys)
                    let result = currentEvents
                        .filter { noteKinds.contains($0.kind) && zappedNoteIds.contains($0.id) }
                        .sorted { a, b in
                            let ta = lastZapAt[a.id] ?? 0, tb = lastZapAt[b.id] ?? 0
                            return ta != tb ? ta > tb : a.created_at > b.created_at
                        }

                    let finalZMap = zMap
                    let accounts = Dictionary(result.compactMap { e in accountFor(e, nil).map { (e.id, $0) } },
                                              uniquingKeysWith: { a, _ in a })
                    guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }
                    await MainActor.run {
                        let newDisplay = Array(result.prefix(self.maxDisplayedItems))
                        if self.displayZappedNotes.map({ $0.id }) != newDisplay.map({ $0.id }) {
                            self.displayZappedNotes = newDisplay
                        }
                        self.pageNoteAccount = accounts
                        self.zapMap = finalZMap
                        self.zapReceiptMap = receipts
                        if !newDisplay.isEmpty { self.zapsHasLoadedOnce = true }
                        self.displayPass &+= 1
                    }
                }
            } else if currentMode == .notes {
                // MARK: - Notes Mode (NostrService.relayTabNoteKinds)
                // Quotes of your notes count as tagging you, `p` or not (QuoteOfMine).
                let ownIds = Set(currentEvents.lazy.filter { isOwn($0.pubkey) }.map(\.id))
                let filtered = currentEvents.filter { event in
                    if !scopeKinds.contains(event.kind) { return false }
                    if currentRecipesOnly && !VaultNoteScope.isRecipe(tags: event.tags) { return false }

                    if blacklist.contains(event.pubkey) { return false }

                    let isMine = isOwn(event.pubkey)
                    let isTagged = event.tags.contains { $0.count >= 2 && $0[0] == "p" && owners.contains($0[1].lowercased()) }
                        || (!isMine && QuoteOfMine.quotes(kind: event.kind, tags: event.tags, isMine: ownIds.contains))
                    let isWhitelisted = whitelist.contains(event.pubkey)
                    let isOutside = !isMine && isTagged && ContentFilter.isOutside(
                        author: event.pubkey, owner: owner, whitelist: whitelist, trusted: trusted)
                    switch currentFilter {
                    case .all:
                        return (isMine || isTagged || isWhitelisted) && !isOutside
                    case .mine: return isMine
                    case .tagged: return !isMine && isTagged && !isOutside
                    case .whitelist:
                        return isWhitelisted && !isMine
                    case .outside: return isOutside
                    }
                }

                // A repost is a second card for a post: when the original is
                // listed with its engagement bar, the repost is already counted
                // there, so drop the card. Several reposts of the same note
                // that isn't listed collapse to the newest one.
                let listedWithEngagement = Set(filtered.lazy
                    .filter { $0.kind != 6 && (isOwn($0.pubkey) || whitelist.contains($0.pubkey)) }
                    .map(\.id))
                var repostTargetsShown = Set<String>()
                // Events arrive newest first, so the first repost kept is the newest.
                let deduped = filtered.filter { event in
                    guard event.kind == 6,
                          let target = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1]
                    else { return true }
                    if listedWithEngagement.contains(target) { return false }
                    return repostTargetsShown.insert(target).inserted
                }

                let result = deduped

                // Compute engagement data (reactions & zaps) for all displayed notes
                let displaySlice = Array(result.prefix(currentMaxDisplayed))
                let displayedIds = Set(displaySlice.map { $0.id })

                var rxMap: [String: [(pubkey: String, emoji: String)]] = [:]
                var rxEmojis: [String: [String: CustomEmoji]] = [:]
                var latestReaction: [String: Date] = [:]
                if !displayedIds.isEmpty {
                    for event in currentEvents where event.kind == 7 {
                        if let targetId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" && displayedIds.contains($0[1]) })?[1] {
                            let emoji = event.content.isEmpty ? "+" : event.content
                            rxMap[targetId, default: []].append((pubkey: event.pubkey, emoji: emoji))
                            if let custom = CustomEmoji.forReaction(content: event.content, tags: event.tags) {
                                rxEmojis[targetId, default: [:]][custom.shortcode] = custom
                            }
                            let d = event.createdAtDate
                            if let existing = latestReaction[targetId] {
                                if d > existing { latestReaction[targetId] = d }
                            } else {
                                latestReaction[targetId] = d
                            }
                        }
                    }
                }

                var noteZaps: [VaultActivity.Zap] = []
                if !displayedIds.isEmpty {
                    let zapReceipts = currentEvents.filter { $0.kind == 9735 }
                    for receipt in zapReceipts {
                        guard let targetId = receipt.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1],
                              displayedIds.contains(targetId) else { continue }
                        guard let descJson = receipt.tags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
                              let descData = descJson.data(using: .utf8),
                              let zapReq = try? JSONSerialization.jsonObject(with: descData) as? [String: Any],
                              let senderPubkey = zapReq["pubkey"] as? String else { continue }
                        // The request's `amount` tag is optional (NIP-57); the paid invoice is not.
                        let amountSats = Int64(LiveChat.zapAmountSats(receiptTags: receipt.tags,
                                                                         requestTags: zapReq["tags"] as? [[String]] ?? []))
                        noteZaps.append(VaultActivity.Zap(sender: senderPubkey, target: targetId,
                                                          sats: amountSats, at: receipt.created_at, receipt: receipt))
                    }
                }
                // A zap receipt is signed by the wallet server, so the relay's
                // block list never catches it: the zapper is checked here.
                let (zMap, _, zapReceiptsByNote) = VaultActivity.zapsOnPosts(noteZaps, targets: displayedIds, owner: owner,
                                                     excludeOwner: false,
                                                     isBlocked: { blacklist.contains($0) })

                // Repost map: noteId -> [reposter pubkeys]
                var rpMap: [String: [String]] = [:]
                if !displayedIds.isEmpty {
                    for event in currentEvents where event.kind == 6 {
                        if let targetId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" && displayedIds.contains($0[1]) })?[1] {
                            rpMap[targetId, default: []].append(event.pubkey)
                        }
                    }
                }

                // Quote map: noteId -> [quoter pubkeys]
                var qtMap: [String: [String]] = [:]
                if !displayedIds.isEmpty {
                    for event in currentEvents where event.kind == 1 {
                        if let targetId = event.tags.first(where: { $0.count >= 2 && $0[0] == "q" && displayedIds.contains($0[1]) })?[1] {
                            qtMap[targetId, default: []].append(event.pubkey)
                        }
                    }
                }

                let finalRxMap = rxMap
                let finalRxEmojis = rxEmojis
                let finalReactionDates = latestReaction
                let finalZMap = zMap
                let finalRpMap = rpMap
                let finalQtMap = qtMap
                let accounts = Dictionary(displaySlice.compactMap { e in accountFor(e, nil).map { (e.id, $0) } },
                                          uniquingKeysWith: { a, _ in a })

                // Skip UI update if a newer generation has been triggered
                guard await MainActor.run(body: { gen == self.updateGeneration }) else { return }

                await MainActor.run {
                    self.displayNotes = displaySlice
                    self.pageNoteAccount = accounts
                    self.reactionMap = finalRxMap
                    self.reactionEmojiMap = finalRxEmojis
                    self.latestReactionDates = finalReactionDates
                    self.zapMap = finalZMap
                    self.zapReceiptMap = zapReceiptsByNote
                    self.repostMap = finalRpMap
                    self.quoteMap = finalQtMap
                    self.notesHasLoadedOnce = true
                    self.displayPass &+= 1
                }
            }
        }
    }

    // MARK: - Computed Properties

    var viewModeTitle: String {
        switch viewMode {
        case .activity: return "Recent"
        case .notes: return "Notes"
        case .media: return "Media"
        case .likes: return "Likes"
        case .zaps: return "Zaps"
        case .bookmarks: return "Bookmarks"
        case .followers: return "Followers"
        }
    }
}
