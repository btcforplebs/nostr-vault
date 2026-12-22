import SwiftUI
import Combine

extension ProfileFeedLoader {
    // MARK: - Loading

    /// Where this person's articles and diVines are likely to be: the relays
    /// the profile reads, their outbox, and diVine's own relay.
    var extrasRelays: [URL] {
        var strings: [String] = []
        if RelayProcessManager.shared.isRunning && !RelayProcessManager.shared.isBooting {
            strings.append(config.nostrURL)
        }
        strings += config.readRelays.prefix(3)
        strings += ProfilePostsLoadPlan.writeRelaysToAsk(nostrService.outboxRelays[pubkey] ?? [], asked: [])
        strings.append(ReelsFeedService.divineRelay)
        var seen = Set<String>()
        return strings.filter { seen.insert($0).inserted }.compactMap { URL(string: $0) }
    }

    /// The page came on screen: header, notes and counts.
    func start() {
        nostrService.fetchMissingProfiles(for: [pubkey], immediate: true)
        // Their newest kind 0 from their own write relays and the indexers:
        // the batch above asks only our relays, and a cached profile is
        // never asked again, so a changed lud16 stayed old here.
        let pubkey = pubkey
        Task { @MainActor [nostrService] in await nostrService.refreshTargetProfile(pubkey) }
        fetchAuthorNotes()
        fetchFollowerCount()
    }

    /// The page went away. Loads in flight die with their connections;
    /// without this a return before the first EOSE skips the notes load
    /// entirely.
    func stop() {
        ProfileNotesSnapshot.Store.shared.save(profileNotes, for: pubkey)
        disconnectClients()
        if isLoadingNotes { isLoadingNotes = false }
        openingPending.removeAll()
        retriedEmptyLoad = false
        if isLoadingOlderNotes { isLoadingOlderNotes = false }
        olderPageSubId = nil
        olderPageRelays.removeAll()
        if isLoadingOlderTaggedNotes { isLoadingOlderTaggedNotes = false }
        olderTaggedSubId = nil
    }

    /// Reloads in place: everything on screen stays until something newer
    /// replaces it, so the page never blanks and refills. New posts are added
    /// at the top, counts change only when a new number arrives, and the
    /// header, Shop and the extra tabs are fetched again. Returns once every
    /// relay has answered the new load, 8s at most, and not before 0.6s, so a
    /// spinner reads as having done something.
    func refresh(shop: SellerListingsLoader, extras: ProfileExtrasLoader) async {
        let started = Date()
        nostrService.fetchMissingProfiles(for: [pubkey], force: true, immediate: true)
        shop.load(pubkey: pubkey, force: true)
        extras.load(pubkey: pubkey, relays: extrasRelays, force: true)

        // A page of older notes in flight dies with its connection; let the
        // next scroll to the bottom ask again.
        stop()
        fetchAuthorNotes()
        fetchFollowerCount()

        while isLoadingNotes, Date().timeIntervalSince(started) < 8 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let shown = Date().timeIntervalSince(started)
        if shown < 0.6 {
            try? await Task.sleep(nanoseconds: UInt64((0.6 - shown) * 1_000_000_000))
        }
    }

    /// Asks each relay for its own follower COUNT and keeps the largest.
    /// Relays hold different subsets of contact lists, so adding their
    /// counts together would double-count; the largest single answer is
    /// the closest to the real number. Your own profile shows the ledger
    /// when it has one; the relays' numbers stand in while your relay is
    /// stopped or still opening it.
    private func fetchFollowerCount() {
        let target = pubkey
        if usesOwnLedger {
            Task { [weak self] in
                let count = await Self.ledgerCount(owner: target)
                guard let count, let self, self.ownLedgerCount != count else { return }
                self.ownLedgerCount = count
            }
            let gate = feedService.feedGate
            Task { [weak self] in
                let inside = await Self.insideLedgerCount(owner: target, gate: gate)
                guard let inside, let self, self.ownInsideCount != inside else { return }
                self.ownInsideCount = inside
            }
        }

        var urls: [URL] = []
        var seen = Set<String>()
        let ownLedger = usesOwnLedger
        // primal answers COUNT; most other popular relays reject it. damus
        // did too, but bans us (Logen 2026-11-29).
        let candidates = ["wss://relay.primal.net"]
            + config.activeFeedRelays.prefix(3)
        for str in candidates where seen.insert(str).inserted {
            if let url = URL(string: str) { urls.append(url) }
        }
        let filter: [String: Any] = ["kinds": [3], "#p": [target]]

        // Each answer goes up as it lands. Someone else's opening load
        // carries no follower lists, so if nobody can count them, a first
        // page of lists is fetched to stand in for the number.
        Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    guard let counts = await NostrService.shared.fetchVertexCounts(target: target),
                          let self else { return }
                    if self.vertexFollowerCount != counts.followers { self.vertexFollowerCount = counts.followers }
                    if self.vertexFollowsCount != counts.follows { self.vertexFollowsCount = counts.follows }
                }
                for url in urls {
                    group.addTask { @MainActor [weak self] in
                        guard let count = await NostrService.shared.fetchCount(from: [url], filter: filter) else { return }
                        guard let self, count > (self.relayFollowerCount ?? -1) else { return }
                        self.relayFollowerCount = count
                    }
                }
            }
            guard !ownLedger, let self, self.vertexFollowerCount == nil,
                  self.relayFollowerCount == nil, self.followerSeenAt.isEmpty else { return }
            self.loadMoreFollowers()
        }
    }

    /// The relays the profile reads from: your own relay when it is up,
    /// three of your read relays, and three of this person's outbox relays.
    var profileRelayURLs: [URL] { profileRelayURLs(includingWriteRelays: true) }

    /// `includingWriteRelays: false` gives the leading relays that are not
    /// this person's: their count is where the write relays start.
    private func profileRelayURLs(includingWriteRelays: Bool) -> [URL] {
        let relayUp = RelayProcessManager.shared.isRunning && !RelayProcessManager.shared.isBooting
        var relays = ProfilePostsLoadPlan.openingRelays(
            local: relayUp ? config.nostrURL : nil,
            readRelays: config.readRelays,
            writeRelays: includingWriteRelays ? nostrService.outboxRelays[pubkey] : nil
        )
        // The Vault's /feed, where the engine stores their notes (lane A-L),
        // right after this device's relay: read first, kept open.
        if relayUp, let feed = EngineProfile.feedRelay { relays.insert(feed, at: 1) }
        return relays.compactMap { URL(string: $0) }
    }

    private func fetchAuthorNotes() {
        guard !isLoadingNotes else { return }
        isLoadingNotes = true
        notesLoadStarted = true
        // Only a first load starts the cursors; the retry of an empty first
        // load is still one.
        if !retriedEmptyLoad { openingFeedsCursors = profileNotes.isEmpty && heldNotes.isEmpty }

        // A repost is the reposter's (`repostedBy`): a stranger's repost of
        // this person's post carries their name as `pubkey`.
        let existing = feedService.notes.filter { ($0.repostedBy ?? $0.pubkey) == pubkey }
        for note in existing {
            if !seenNoteIds.contains(note.id) {
                seenNoteIds.insert(note.id)
                pending.notes.append(note)
            }
        }
        // The last visit's newest posts, so a profile seen before opens
        // filled; what the relays send merges in around them. Only on a
        // first load: a refresh keeps what is on screen, older pages
        // included, and dropping kept posts there could leave a hole.
        snapshotNotes = profileNotes.isEmpty ? ProfileNotesSnapshot.Store.shared.notes(for: pubkey) : []
        for note in snapshotNotes where seenNoteIds.insert(note.id).inserted {
            pending.notes.append(note)
        }
        openingFetchedIds.removeAll()
        flushPendingNotes()

        let relayURLs = profileRelayURLs
        let pubkey = pubkey
        let notesFilter: [String: Any] = [
            "kinds": [1, 6, 30023, NIP88Poll.kind],
            "authors": [pubkey],
            "limit": Self.openingNotesLimit
        ]
        let profileFilter: [String: Any] = ["kinds": [0], "authors": [pubkey], "limit": 1]
        let contactFilter: [String: Any] = ["kinds": [3], "authors": [pubkey], "limit": 1]
        let taggedFilter: [String: Any] = [
            "kinds": [1, 6, 30023, NIP88Poll.kind],
            "#p": [pubkey],
            "limit": 50
        ]
        var filters: [Any] = [notesFilter, profileFilter, contactFilter, taggedFilter]
        // Followers: a sample, for your own list when your relay's ledger is
        // not open. Anyone else's wait for their Followers list to open
        // (`loadMoreFollowers`): each one is a whole contact list, and 100 of
        // them from primal alone came to 7 MB on every open, parsed ahead of
        // the tagged notes and the end of loading. The header's number comes
        // from Vertex and COUNT.
        if usesOwnLedger {
            filters.append(["kinds": [3], "#p": [pubkey], "limit": 100] as [String: Any])
        }

        // Each relay gives up on its own (`relayAnswerTimeout` from when it
        // opens), so loading lasts until the relay list has answered and the
        // write relays it names have replied. One cap on the whole load left
        // write relays found at 5 s about 3 s, and new profiles came up empty.
        notesLoadToken += 1
        openingIncomplete = false
        openingPending = Set(relayURLs.indices)
        openingWriteRelays = Set(profileRelayURLs(includingWriteRelays: false).count..<relayURLs.count)
        openingWriteFinished = 0
        openingFilters = filters
        for url in relayURLs { openProfileRelay(url) }
        lookUpOutboxIfMissing()
        askEngineForNotes()
        if openingPending.isEmpty { finishOpeningLoad() }
    }

    /// Opens one relay of the profile's load and sends it the opening REQ.
    /// Its index in `profileLinks` is how its answers are counted. It rides
    /// the relay's shared lookup socket (`ProfileRelayLink`).
    private func openProfileRelay(_ url: URL) {
        let relay = profileLinks.count
        let filters = openingFilters.compactMap { $0 as? [String: Any] }
        let link = ProfileRelayLink(
            url: url, pool: .shared, parseQueue: parseQueue,
            onMessage: { [weak self] message in self?.handleProfileNoteMessage(message, relay: relay) },
            onUnanswered: { [weak self] subId in
                // Refused, cooling down or never answered: it will send
                // nothing, so it has answered too.
                if subId.hasPrefix("profile-") { self?.openingRelayAnswered(relay, finished: false) }
            })
        profileLinks.append(link)
        askedRelays.insert(Self.relayKey(url.absoluteString))
        beginOpeningCursor(relay: relay)
        link.request(subId: "profile-\(UUID().uuidString.prefix(6))", filters: filters, keepOpen: true)

        // A relay that connects and never answers counts as answered.
        let token = notesLoadToken
        DispatchQueue.main.asyncAfter(deadline: .now() + ProfilePostsLoadPlan.relayAnswerTimeout) { [weak self] in
            guard let self, token == self.notesLoadToken else { return }
            self.openingRelayAnswered(relay, finished: false)
        }
    }

    /// Adds a relay to the opening load already under way.
    /// Relays joining late are theirs: their write relays, or the public
    /// relays standing in when they list none.
    private func joinOpeningLoad(_ str: String) {
        guard !askedRelays.contains(Self.relayKey(str)), let url = URL(string: str) else { return }
        openingPending.insert(profileLinks.count)
        openingWriteRelays.insert(profileLinks.count)
        openProfileRelay(url)
    }

    /// Someone you don't follow (most of the WoT) has no relay list cached,
    /// so the opening load never reached the relays they post to and their
    /// page came up empty. Their kind 10002 is looked up, and the relays it
    /// names join the load already open: nothing on screen is redrawn, and
    /// "Loading…" holds until the lookup answers or gives up.
    private func lookUpOutboxIfMissing() {
        guard nostrService.outboxRelays[pubkey] == nil else { return }
        // Their relay list is known and names no write relays, or this is
        // the retry and the first lookup already found none: nothing to
        // look up, go straight to the big public relays.
        if nostrService.relayLists[pubkey] != nil || retriedEmptyLoad {
            addFallbackRelays()
            return
        }
        let token = notesLoadToken
        openingPending.insert(Self.outboxLookup)
        // The engine's directory (lane A-L): one batched, stored lookup, so
        // an answer of "no list" goes to the public relays at once instead
        // of after the lookup's timeout.
        nostrService.relayListsFor([pubkey]) { [weak self] answered in
            guard answered, let self, token == self.notesLoadToken,
                  self.openingPending.contains(Self.outboxLookup),
                  self.nostrService.outboxRelays[self.pubkey] == nil else { return }
            self.addFallbackRelays()
            self.openingRelayAnswered(Self.outboxLookup, finished: true)
        }

        nostrService.$outboxRelays
            .compactMap { [pubkey] in $0[pubkey] }
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] outbox in
                // A list that lands after the lookup gave up still joins
                // while the page is loading.
                guard let self, token == self.notesLoadToken, self.isLoadingNotes else { return }
                for str in ProfilePostsLoadPlan.writeRelaysToAsk(outbox, asked: self.askedRelays) {
                    self.joinOpeningLoad(str)
                }
                self.openingRelayAnswered(Self.outboxLookup, finished: true)
            }
            .store(in: &profileCancellables)

        // No list by the time the lookup gives up means none was found:
        // ask the big public relays instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + ProfilePostsLoadPlan.relayListTimeout) { [weak self] in
            guard let self, token == self.notesLoadToken,
                  self.openingPending.contains(Self.outboxLookup) else { return }
            self.addFallbackRelays()
            self.openingRelayAnswered(Self.outboxLookup, finished: true)
        }
    }

    /// The engine pages their notes from their own relays into /feed, which
    /// this load reads and keeps open (lane A-L). Someone no relay could be
    /// asked for gets the public relays, as a missing list does.
    private func askEngineForNotes() {
        guard EngineProfile.feedRelay != nil else { return }
        let token = notesLoadToken, pubkey = pubkey
        Task { [weak self] in
            let res = await EngineProfile.load(pubkey, until: Int64(Date().timeIntervalSince1970))
            guard let self, let res, token == self.notesLoadToken else { return }
            // This call moved every relay's cursor down a full page, and the
            // scroll carries on below it: a stranger's notes in it (not in
            // /feed) are shown now or never (Tron #3555 M2).
            self.showEngineEvents(res.events)
            guard self.isLoadingNotes, res.unreached.contains(pubkey) else { return }
            self.addFallbackRelays()
        }
    }

    /// primus, primal and snort, for someone with no write relays known.
    private func addFallbackRelays() {
        let extra = ProfilePostsLoadPlan.fallbackRelays(
            writeRelays: nostrService.outboxRelays[pubkey], asked: askedRelays)
        for str in extra { joinOpeningLoad(str) }
    }

    /// Stands in `openingPending` for the relay-list lookup.
    private static let outboxLookup = -1

    /// One spelling per relay, so "wss://x/" and "wss://X" count once.
    static func relayKey(_ url: String) -> String {
        ProfilePostsLoadPlan.relayKey(url)
    }

    /// `finished` is false for a timeout, a failed connection or a CLOSED:
    /// the relay may have more than it sent.
    ///
    /// Loading also ends early, once there are posts and one of their own
    /// relays has sent everything it has (`ProfilePostsLoadPlan.canEndEarly`):
    /// a slow or dead relay no longer holds "Loading…", the empty tabs'
    /// paging and the refresh spinner for its whole timeout. The opening
    /// subscription stays open, so what the rest send still comes in.
    private func openingRelayAnswered(_ relay: Int, finished: Bool) {
        guard openingPending.remove(relay) != nil else { return }
        openingCursorAnswered(relay: relay, finished: finished)
        if !finished { openingIncomplete = true }
        if finished && openingWriteRelays.contains(relay) { openingWriteFinished += 1 }
        guard isLoadingNotes else { return }
        if openingPending.isEmpty {
            finishOpeningLoad()
            return
        }
        flushPendingNotes()
        let readPending = openingPending.subtracting(openingWriteRelays).subtracting([Self.outboxLookup]).count
        if ProfilePostsLoadPlan.canEndEarly(
            postsFound: profileNotes.count,
            lookupPending: openingPending.contains(Self.outboxLookup),
            readPending: readPending,
            writeAsked: openingWriteRelays.count,
            writeFinished: openingWriteFinished) {
            finishOpeningLoad()
        }
    }

    /// Every relay has answered or given up. No posts at all, with a relay
    /// that did not finish, gets one more try with fresh connections before
    /// the page says there are none.
    private func finishOpeningLoad() {
        flushPendingNotes()
        // Posts kept from the last visit that no relay sent again are not
        // proof the relays answered: an empty load still gets its retry.
        let keptOnly = Set(snapshotNotes.map(\.id)).subtracting(openingFetchedIds).count
        if ProfilePostsLoadPlan.shouldRetry(postsFound: profileNotes.count - keptOnly, alreadyRetried: retriedEmptyLoad,
                                            everyRelayFinished: !openingIncomplete) {
            retriedEmptyLoad = true
            disconnectClients()
            isLoadingNotes = false   // fetchAuthorNotes starts only when idle
            fetchAuthorNotes()
            return
        }
        isLoadingNotes = false
        settleSnapshot()
    }

    /// The relays have answered: keep the newest posts for the next visit.
    /// Kept posts below the paging floor are already waiting in `heldNotes`
    /// (split as they came in, `flushPendingNotes`), so none hides a gap.
    private func settleSnapshot() {
        snapshotNotes = []
        ProfileNotesSnapshot.Store.shared.save(profileNotes, for: pubkey)
    }

    /// The opening load's `limit` for this person's posts.
    static let openingNotesLimit = 50

    func handleProfileNoteMessage(_ message: ProfileRelayMessage, relay: Int) {
        switch message {
        case .event(let event, let subId):
            // Anyone can sign any created_at. One out of range would trap in
            // date math or pin shownMetadataAt/shownContactsAt above every
            // real update (FeedEventTime).
            guard FeedEventTime.isSane(event.created_at) else { return }

            // Handle kind 0 (profile metadata) from the target user
            if event.kind == 0, event.pubkey == pubkey {
                guard event.created_at >= shownMetadataAt else { return }
                shownMetadataAt = event.created_at
                if let result = ProfileRepository.parseMetadataContent(
                    event.content, pubkey: pubkey,
                    existingProfile: nostrService.profiles[pubkey],
                    createdAt: event.created_at
                ), result.changed {
                    nostrService.profiles[pubkey] = result.profile
                }
                return
            }

            if event.kind == 3 {
                if event.pubkey == pubkey {
                    let pTags = event.tags.filter { $0.count >= 2 && $0[0] == "p" }
                    guard event.created_at >= shownContactsAt else { return }
                    shownContactsAt = event.created_at
                    // This user's own contact list → extract following count and followsMe.
                    // followsMe is true if they follow ANY of our accounts (owner or
                    // whitelisted) so the badge is consistent across account switches.
                    // Every relay sends its own copy of the same list; only a
                    // change is published.
                    var seenTags = Set<String>()
                    let list = pTags.map { $0[1] }.filter { $0 != pubkey && seenTags.insert($0).inserted }
                    if followingList != list { followingList = list }
                    let count = pTags.filter { $0[1] != pubkey }.count
                    if followingCount != count { followingCount = count }
                    let ourHexKeys: Set<String> = Set(ConfigService.shared.allAccountNpubs.compactMap { Bech32.decode($0)?.hexString })
                    if !ourHexKeys.isEmpty {
                        let follows = pTags.contains { ourHexKeys.contains($0[1]) }
                        if followsMe != follows { followsMe = follows }
                    }
                } else {
                    // Someone else's contact list containing this pubkey → they
                    // follow this user. Published with the next flush.
                    pendingFollowers[event.pubkey] = max(pendingFollowers[event.pubkey] ?? 0, event.created_at)
                    scheduleFlush()
                }
                return
            }

            // Check if this is a tagged event (authored by someone else, but p-tagging the profile user)
            let isTaggedEvent = event.pubkey != pubkey &&
                [1, 6, 30023, NIP88Poll.kind].contains(event.kind) &&
                event.tags.contains(where: { $0.count >= 2 && $0[0] == "p" && $0[1] == pubkey })

            if isTaggedEvent {
                guard !seenTaggedIds.contains(event.id) else { return }
                seenTaggedIds.insert(event.id)

                pending.tagged.append(FeedNote(
                    id: event.id,
                    pubkey: event.pubkey,
                    content: event.content,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                    tags: event.tags,
                    kind: event.kind
                ))
                scheduleFlush()

                // Fetch profile for the tagger
                if nostrService.profiles[event.pubkey] == nil {
                    nostrService.fetchMissingProfiles(for: [event.pubkey])
                }

                // Trigger fetch of the original note for empty-content reposts
                if event.kind == 6 && event.content.isEmpty,
                   let refId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1] {
                    feedService.fetchMissingNote(id: refId)
                }

                return
            }

            // For notes (kind 1, 6, 30023), only show from the target user
            guard event.pubkey == pubkey else { return }

            if isLoadingNotes { openingFetchedIds.insert(event.id) }
            // Every post a relay sends counts toward its page, seen or not.
            cursorReceived(relay: relay, subId: subId, at: event.created_at)

            guard !seenNoteIds.contains(event.id) else { return }
            seenNoteIds.insert(event.id)

            pending.notes.append(FeedNote(
                id: event.id,
                pubkey: event.pubkey,
                content: event.content,
                createdAt: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                tags: event.tags,
                kind: event.kind
            ))
            scheduleFlush()

            // Trigger fetch of the original note for empty-content reposts
            if event.kind == 6 && event.content.isEmpty,
               let refId = event.tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1] {
                feedService.fetchMissingNote(id: refId)
            }

            if nostrService.profiles[pubkey] == nil {
                nostrService.fetchMissingProfiles(for: [pubkey])
            }
        case .done(let subId, let refused):
            // Page bookkeeping counts the lists, so they must be complete.
            flushPendingNotes()
            if subId.hasPrefix("followers-page-") {
                guard subId == followerPageSubId else { return }
                followerPageRelayAnswered(relay)
            } else if subId.hasPrefix("older-tagged-") {
                guard subId == olderTaggedSubId else { return }
                olderTaggedAnswers += 1
                if olderTaggedAnswers >= olderTaggedExpected {
                    finishOlderTaggedPage(token: olderTaggedToken)
                }
            } else if subId.hasPrefix("older-") {
                guard subId == olderPageSubId else { return }
                if let key = cursorKey(relay) { cursors.answered(key, finished: !refused) }
                olderPageAnswers += 1
                if olderPageAnswers >= olderPageExpected {
                    finishOlderPage(token: olderPageToken)
                }
            } else {
                // The opening subscription is deliberately left open — it is also
                // how new posts reach the profile while it is on screen.
                openingRelayAnswered(relay, finished: !refused)
            }
        }
    }
}
