import Foundation
import Combine
import SwiftUI

extension FeedService {
    /// Called on processingQueue for every message on a feed connection.
    /// Parses it once, for the feed and for the copy kept on your relay
    /// (`inject`, external relays only). It was parsed four times (Tom's perf
    /// sweep 11-01 #4).
    nonisolated func handleFeedRelayMessage(_ msg: String, totalRelays: Int, inject: Bool, relayKey: String = "") {
        guard let frame = RelayFrame.parse(msg) else { return }
        // The WOT globe's live arrivals share this connection: they're its own,
        // and never go in your relay.
        if GlobeArcs.isGlobeFrame(type: frame.type, json: frame.json) { return }
        // The old feed's frames on a socket kept across a tab switch.
        if let subId = frame.json.count >= 2 ? frame.json[1] as? String : nil,
           FeedSpeedPolicy.isStaleFeedSub(subId, current: bgAccumulator.feedSubGeneration) {
            if inject { injectExternalFrame(type: frame.type, json: frame.json) }
            return
        }
        if !relayKey.isEmpty { trackChunkFrame(type: frame.type, json: frame.json, relayKey: relayKey) }
        handleFeedFrame(type: frame.type, json: frame.json, totalRelays: totalRelays)
        if inject { injectExternalFrame(type: frame.type, json: frame.json) }
    }

    /// Accumulates one parsed feed message in background buffers. A periodic
    /// flush delivers batched results to the main thread.
    private nonisolated func handleFeedFrame(type: String, json: [Any], totalRelays: Int) {

        // A relay that CLOSEs the primary REQ has answered all it will: count
        // it, or the load waits out its 20 s timeout for an EOSE never sent.
        let closesPrimary = type == "CLOSED" && (json.count >= 2 ? json[1] as? String : nil)?.hasPrefix("feed-") == true
        if type == "EOSE" || closesPrimary {
            // Only count EOSE from the primary feed subscription (prefix "feed-"),
            // not auxiliary subs (mentions "m-", reactions "rx-", zaps "zaps-")
            // which would inflate the count and end loading prematurely.
            let subId = json.count >= 2 ? json[1] as? String : nil
            let isPrimaryFeed = subId?.hasPrefix("feed-") == true
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // A CLOSED after this relay's EOSE on the same sub has
                // already been counted (Tron, #3466).
                let closedAfterEose = closesPrimary && subId.flatMap { self.subIdToRelayKey[$0] }
                    .map { self.primaryEoseRelays.contains($0) } == true
                if isPrimaryFeed && !closedAfterEose {
                    self.eoseCount += 1
                    if !self.hasFeedAnswer { self.hasFeedAnswer = true }

                    // Dispatch deferred auxiliary subscriptions now that
                    // this relay's primary feed content has arrived.
                    if let subId = subId,
                       let relayKey = self.subIdToRelayKey[subId],
                       !self.primaryEoseRelays.contains(relayKey),
                       let client = self.feedClients[relayKey] {
                        self.primaryEoseRelays.insert(relayKey)
                        self.sendAuxiliarySubscriptions(client: client, label: relayKey)
                    }
                }
                if self.eoseCount >= totalRelays {
                    // Once the count is reached, every later EOSE lands here
                    // too: each relay's mentions, reactions, zaps and deletes,
                    // and every older page. Forcing a flush and republishing
                    // the same flags on each one rebuilt the feed in a burst
                    // after every reconcile; the flush timer covers them.
                    let finishing = isPrimaryFeed || self.isLoadingFeed || self.isSyncing
                    if finishing {
                        self.finishFeedLoad(totalRelays: totalRelays)
                    } else {
                        self.publishFeedLoaded()
                    }
                }
            }
            return
        }

        // Intercept lookup responses (notes by id and naddr quotes) from reused
        // active connections. These come back on the permanent feed pipeline
        // but belong to the lookup handler, which matches each one against
        // what was asked for and puts it where the quote or thread card reads
        // it. In the feed they were run through the spam rule and, when not
        // dropped, never reached the card.
        if type == "EVENT", json.count >= 2,
           let subId = json[1] as? String, FeedSpeedPolicy.isLookupReply(subId: subId) {
            guard let ev = verifiedParentEvent(json: json) else { return }
            DispatchQueue.main.async { [weak self] in
                self?.handleParentNoteFetch(ev)
            }
            return
        }

        guard type == "EVENT", json.count >= 3,
              let ev = json[2] as? [String: Any],
              let id        = ev["id"]         as? String,
              let pubkey    = ev["pubkey"]      as? String,
              let content   = ev["content"]     as? String,
              let createdAt = ev["created_at"]  as? Int64,
              let kind      = ev["kind"]        as? Int,
              let tags      = ev["tags"]        as? [[String]]
        else { return }

        // Drop events dated before 1970 or more than 60 s ahead. A negative
        // or extreme created_at traps later in date math and page cursors
        // (FeedEventTime); the tighter 60 s future rule keeps feed order sane.
        guard FeedEventTime.isSane(createdAt),
              createdAt <= FeedEventTime.nowSeconds() + 60 else {
            return
        }

        // Comments on videos, articles and other kinds are not note threads.
        if kind == NIP10Thread.commentKind && !NIP10Thread.isNoteComment(kind: kind, tags: tags) {
            return
        }

        // Your own deletion requests, from this device or another.
        if kind == DeletedNotes.requestKind {
            handleDeleteRequest(ev)
            return
        }

        // Handle Reactions (Kind 7) — track for self-like detection + per-note counting
        if kind == 7 {
            if let targetId = tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1] {
                let acc = self.bgAccumulator
                let reaction = EngagementTracker.ReactionEvent(
                    targetId: targetId, pubkey: pubkey, eventId: id,
                    content: ev["content"] as? String ?? "")
                processingQueue.async { [weak self] in
                    // Deduplicate reactions from multiple relays
                    guard !acc.seenEngagementIds.contains(reaction.eventId) else { return }
                    acc.seenEngagementIds.insert(reaction.eventId)
                    acc.reactionEvents.append(reaction)
                    self?.scheduleBackgroundFlush()
                }
            }
            return
        }

        // Handle Zap Receipts (Kind 9735) and Zap Requests (Kind 9734)
        // Forward to NostrService so ViewerView can access them via nostrService.events
        if kind == 9735 || kind == 9734 {
            if let evData = try? JSONSerialization.data(withJSONObject: ev),
               let event = try? JSONDecoder().decode(NostrEvent.self, from: evData) {
                DispatchQueue.main.async {
                    if kind == 9735 {
                        guard let recipientPubkey = tags.first(where: { $0.count >= 2 && $0[0] == "p" })?[1] else { return }
                        Task {
                            guard await ZapValidationService.isValidReceipt(pubkey: pubkey, recipientPubkey: recipientPubkey) else { return }
                            NostrService.shared.injectEvent(event)
                        }
                    } else {
                        NostrService.shared.injectEvent(event)
                    }
                }
            }
            return
        }

        // FeedNote.init handles kind 6 JSON embedding internally: it swaps to the inner
        // author/content/tags and sets repostedBy. Passing the raw event through is enough.
        // It also holds a generic repost (16) as a 6.
        if kind == GenericRepost.kind && !GenericRepost.isShown(tags: tags, content: content) { return }
        let feedKind = kind == GenericRepost.kind ? 6 : kind
        // Whether FeedNote verified the embedded event, so the raw-event cache
        // below never keeps an unsigned one (verified once, here).
        var embedVerified = false
        let note = FeedNote(
            id: id,
            pubkey: pubkey,
            content: content,
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
            tags: tags,
            kind: feedKind,
            repostedBy: feedKind == 6 ? pubkey : nil,
            verify: { json in
                embedVerified = NostrEventVerifier.isValid(json: json)
                return embedVerified
            }
        )

        // Filter out obvious spam/noise from being processed. A repost that
        // only points at the original (empty content plus an `e` tag) is valid
        // NIP-18 and the row fetches what it points at — but the empty-content
        // rule threw it away: 2 of the 9 notes missing from two hours of a
        // Following feed on 2026-10-04 were these.
        let isBareRepost = note.kind == 6 && note.content.isEmpty && note.repostedEventId != nil
        if !isBareRepost, FeedNote.isFeedNoise(kind: note.kind, content: note.content, tags: note.tags) {
            return
        }

        // NIP-18: Cache raw event JSON for repost embedding.
        // For kind 1/30023: serialize the full event dict (includes sig).
        // For kind 6 with embedded content: the content IS the inner event's JSON.
        var rawEntries: [(id: String, json: String)] = []
        if kind == 1 || kind == 30023 || kind == NIP10Thread.commentKind || kind == NIP88Poll.kind
            || kind == FeedNote.pictureKind || kind == FeedNote.highlightKind {
            if let data = try? JSONSerialization.data(withJSONObject: ev, options: []),
               let json = String(data: data, encoding: .utf8) {
                rawEntries.append((id: id, json: json))
            }
        }
        // Only a verified embedded event: this cache is what the user's own
        // repost re-publishes, so a forged one would go out under their key.
        if feedKind == 6, embedVerified, !content.isEmpty,
           let innerData = content.data(using: .utf8),
           let inner = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any],
           let innerId = inner["id"] as? String {
            rawEntries.append((id: innerId, json: content))
        }

        // Accumulate on processing queue — NO per-event main thread dispatch.
        // The frame passed the stale check in this generation; a switch may
        // already be queued ahead of the block below.
        let acc = self.bgAccumulator
        let generation = acc.feedSubGeneration
        processingQueue.async { [weak self] in
            acc.addPost(note, sender: pubkey, rawEntries: rawEntries, generation: generation)

            // Track engagement: reposts (kind 6 and 16), each person once per note
            if feedKind == 6 {
                if let targetId = tags.first(where: { $0.count >= 2 && $0[0] == "e" })?[1],
                   EngagementTracker.isNewReposter(targetId: targetId, pubkey: pubkey, seen: &acc.seenEngagementIds) {
                    acc.repostTargets.append(targetId)
                }
            }

            // Parents are prefetched in applySnapshot (proactive, so they arrive before
            // the child row appears). Repost/quoted fetches still happen on onAppear.
            self?.scheduleBackgroundFlush()
        }
    }

    /// Schedule a single coalesced flush of the background buffers → main thread.
    /// Must be called on processingQueue.
    private nonisolated func scheduleBackgroundFlush() {
        dispatchPrecondition(condition: .onQueue(processingQueue))
        let acc = bgAccumulator
        guard !acc.flushScheduled else { return }
        acc.flushScheduled = true
        processingQueue.asyncAfter(deadline: .now() + acc.effectiveFlushInterval) { [weak self] in
            self?.deliverBackgroundBatch()
        }
    }

    /// Take everything accumulated on the processing queue and deliver it to main in one dispatch.
    private nonisolated func deliverBackgroundBatch() {
        dispatchPrecondition(condition: .onQueue(processingQueue))
        let snap = bgAccumulator.drain()

        guard !snap.notes.isEmpty || !snap.reactionEvents.isEmpty || !snap.repostTargets.isEmpty else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.applySnapshot(snap)
        }
    }

    /// Ends a feed load once every relay has answered. The loading flags go
    /// false now, at the last EOSE, as they did before 118; the buffers are
    /// drained on processingQueue, behind the frames already queued, and
    /// merged in one main hop the way the load merged them (`asLoad`).
    /// It used a sync wait on processingQueue from main, which held main for
    /// ~4 of the first 5 s after a return (Tidy's 118 review, item 1).
    ///
    /// 118 kept the flags true until that hop. The hop waits behind the
    /// whole parse backlog, so for seconds the reader scrolled a feed still
    /// marked loading: threaded cards re-sorted by activity on every regroup
    /// (`FeedThreadGrouping.placeThreads`), new top posts went straight into
    /// the list instead of behind the New Posts pill, and every later EOSE
    /// (mentions, reactions, zaps) counted as finishing and queued another
    /// drain and forced flush (Logen's 118 video, 12-13).
    private func finishFeedLoad(totalRelays: Int) {
        publishFeedLoaded()
        let load = feedLoadingTimeout?.fireDate
        let acc = bgAccumulator
        processingQueue.async { [weak self] in
            let snap = acc.drain()
            acc.isInitialLoad = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.applySnapshot(snap)
                self.flushNoteBuffer(asLoad: true)
                // Merged: only now is the load over (`unfinishedSince`),
                // unless a newer one has begun or this was an older page.
                if self.feedLoadingTimeout?.fireDate == load, self.pageLoadTimeout?.isValid != true { self.feedLoadingTimeout?.invalidate() }
            }
        }
    }

    /// The loading flags off and the status line set, after the last EOSE.
    private func publishFeedLoaded() {
        if isLoadingFeed { isLoadingFeed = false }
        if isSyncing { isSyncing = false }
        let status = liveOrPendingStatus
        if connectionStatus != status { connectionStatus = status }
    }

    /// Apply a drained snapshot to main-actor state. Posts drained for a feed
    /// left since (tab or account switch) are not applied.
    private func applySnapshot(_ drained: BackgroundAccumulator.Snapshot) {
        let snap = drained.applicable(to: feedSubGeneration)
        var added = false
        var parentIdsToFetch: [String] = []
        var referencedAuthors = Set<String>()
        for note in snap.notes {
            let ts = FeedEventTime.seconds(note.createdAt)
            // Posts already here count too: a full load of a restored feed may
            // bring nothing new, and would leave the time at 0. A batch landing
            // after pauseFeed does not: that load was cut off.
            if ts > lastEventTimestamp, !isPaused {
                lastEventTimestamp = ts
            }
            guard !seenIds.contains(note.id), !hidesDeleted(note) else { continue }
            seenIds.insert(note.id)
            noteBuffer.append(note)
            added = true
            // Prefetch parents proactively so they're cached before the row scrolls
            // into view — otherwise the child renders before the parent arrives.
            if let parentId = note.parentEventId {
                parentIdsToFetch.append(parentId)
            }
            if noteRelayHints.count > 5000 { noteRelayHints.removeAll() }
            if noteAuthorHints.count > 5000 { noteAuthorHints.removeAll() }
            // `e` and NIP-22 `E` tags; loopback/LAN hints are dropped (a
            // phone-only poster's hint is their own 127.0.0.1).
            let hints = ParentLookupRelays.hints(note.tags)
            for hint in hints {
                if let relay = hint.relay { noteRelayHints[hint.id] = URL(string: relay) }
                if let author = hint.author { noteAuthorHints[hint.id] = author }
            }
            rememberQuoteHints(in: note.content)
            // Older clients leave the e-tag pubkey slot empty; the direct
            // parent's author is then the reply's p-tag.
            if let parentId = note.parentEventId, noteAuthorHints[parentId] == nil,
               let replyTo = note.replyToPubkey {
                noteAuthorHints[parentId] = replyTo
            }
            for hint in hints {
                if let author = noteAuthorHints[hint.id] { referencedAuthors.insert(author) }
            }
            // The thread root too: a deep reply's parent is not its root, and
            // threaded mode heads the card with the root. Waiting to walk the
            // chain one fetch at a time left cards on "Loading the start of
            // this thread…" for a second each.
            // NIP-22 names a comment's root only in its `E` tag.
            if let rootId = NIP10Thread.rootEventId(kind: note.kind, tags: note.tags),
               rootId != note.parentEventId {
                parentIdsToFetch.append(rootId)
            }
        }
        trimSeenIdsIfNeeded()

        // Load the referenced authors' relay lists before the fetch flushes,
        // so its first pass can already ask their own relays.
        requestRelayLists(for: referencedAuthors)
        for parentId in parentIdsToFetch {
            fetchMissingNote(id: parentId)
        }

        let uniquePubkeys = Set(snap.profiles).subtracting(Set(NostrService.shared.profiles.keys))
        if !uniquePubkeys.isEmpty {
            NostrService.shared.fetchMissingProfiles(for: Array(uniquePubkeys))
        }

        // Process reaction events: self-like detection + per-note counting
        let hasEngagement = !snap.reactionEvents.isEmpty || !snap.repostTargets.isEmpty
        if hasEngagement {
            let ownerHex = NostrService.shared.activeHexPubkey

            // Self-likes: reactions authored by the owner
            let selfReactions = EngagementTracker.detectSelfReactions(
                reactions: snap.reactionEvents, ownerHex: ownerHex, retracted: retractedReactionIds)
            if !selfReactions.isEmpty {
                let before = likedEventIds.count
                likedEventIds.formUnion(selfReactions.keys)
                var changed = likedEventIds.count > before
                // Only fills in notes with no known reaction. One made here
                // (signed, or still signing) is the one to show and to delete
                // on removal; an older echo of a replaced one must not win.
                for (noteId, rx) in selfReactions where myReactions[noteId] == nil {
                    myReactions[noteId] = rx
                    changed = true
                }
                if changed {
                    saveInteractionState()
                }
            }

            // Merge engagement counts (single dictionary assignment for one @Published update)
            noteStats = EngagementTracker.mergeEngagementCounts(
                reactions: snap.reactionEvents,
                repostTargets: snap.repostTargets,
                currentStats: noteStats,
                retracted: retractedReactionIds
            )
        }

        // Merge raw event JSON entries into the cache for NIP-18 repost embedding.
        // Must go through cacheRawEvent so the FIFO order array stays in sync
        // (it also enforces the size cap).
        for entry in snap.rawEventEntries {
            cacheRawEvent(id: entry.id, json: entry.json)
        }

        if added {
            scheduleNoteFlush()
        }
    }

    /// Filters the feed again on the next note flush, however many ask before then.
    func refilterAfterNextFlush() {
        refilterOnNextFlush = true
        scheduleNoteFlush()
    }

    private func scheduleNoteFlush() {
        guard noteFlushTimer == nil else { return }
        // Global still streams, at four flushes a second. At 0.05 s each
        // flush re-filtered and redrew the whole feed on the main thread 20
        // times a second (Mac sweep 11-01 #3).
        let interval: TimeInterval = isGlobalLikeMode ? 0.25 : 0.8
        noteFlushTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.flushNoteBuffer()
            }
        }
    }

    /// The feed's order: newest first, ties by id.
    nonisolated static func newestFirst(_ a: FeedNote, _ b: FeedNote) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id > b.id
    }

    /// `asLoad`: the last batch of a load that has just ended, merged as the
    /// load merged the rest (see `finishFeedLoad`).
    func flushNoteBuffer(asLoad: Bool = false) {
        noteFlushTimer?.invalidate()
        noteFlushTimer = nil
        let mergesAsLoad = asLoad || isLoadingFeed
        let refilter = refilterOnNextFlush
        refilterOnNextFlush = false
        guard !noteBuffer.isEmpty else {
            if refilter { recomputeFilteredNotes() }
            return
        }

        // Take, not removeAll(keepingCapacity:): a burst would otherwise
        // leave its full-size storage allocated behind every flush.
        let batch = BufferTake.take(&noteBuffer)

        // A post that arrives through the feed itself can be the parent (or
        // repost original, or quote) another row is waiting on. Only fetched
        // parents used to signal, so those rows kept their loading skeleton
        // until something unrelated rebuilt them, though the note was here.
        for note in batch { noteReferencedNoteArrived(note.id) }

        // Prefetch media content types for the batch — moves HTTP HEAD detection
        // out of the rendering path so FeedMediaView has cached types when it renders.
        // Cap at 50 URLs per flush to avoid excessive HTTP HEAD requests in the background.
        let allMediaURLs = Array(batch.flatMap { $0.mediaURLs }.prefix(50))
        if !allMediaURLs.isEmpty {
            MediaTypeDetector.shared.prefetchContentTypes(for: allMediaURLs)
        }

        // During initial load, add everything at once then sort once.
        // Build the array locally to avoid multiple @Published mutations
        // (each triggers objectWillChange and a SwiftUI body re-evaluation).
        if notes.isEmpty || mergesAsLoad {
            var updated = OrderedMerge.inserting(batch, into: notes, by: Self.newestFirst)
            if updated.count > Self.maxNotes {
                updated.removeLast(updated.count - Self.maxNotes)
            }
            notes = updated  // single @Published assignment
            LoadTiming.feedPublished(count: updated.count)
            recomputeFilteredNotes()
            return
        }

        // Live updates: buffer new top-level notes to prevent feed jumping
        let newestDate = notes.first?.createdAt ?? Date.distantPast
        let driftThreshold = newestDate.addingTimeInterval(-60) // 60 seconds grace period for relay clock drift

        var toAdd: [FeedNote] = []
        var toPending: [FeedNote] = []

        for note in batch {
            if note.createdAt > driftThreshold && !note.isReply {
                // Always buffer new top-of-feed notes as pending to prevent
                // scroll disruption. FeedView auto-applies them when autoLoad is on.
                toPending.append(note)
            } else {
                toAdd.append(note)
            }
        }

        if !toAdd.isEmpty {
            // Build locally, assign once to minimize objectWillChange notifications
            var updated = OrderedMerge.inserting(toAdd, into: notes, by: Self.newestFirst)
            if updated.count > Self.maxNotes {
                updated.removeLast(updated.count - Self.maxNotes)
            }
            notes = updated
        }

        if !toPending.isEmpty {
            let updatedPending = pendingNotes + toPending
            let uniqueMap = Dictionary(updatedPending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var sorted = uniqueMap.values.sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id > $1.id
            }
            // Drop oldest pending notes to prevent unbounded memory growth
            if sorted.count > Self.maxPendingNotes {
                sorted.removeLast(sorted.count - Self.maxPendingNotes)
            }
            pendingNotes = sorted
        }

        if !toAdd.isEmpty || refilter {
            recomputeFilteredNotes()
        }

        trimEngagementStateIfNeeded()
    }

    /// Trim noteStats to only contain entries for notes currently in memory.
    /// Called after notes are flushed to prevent unbounded growth of engagement data.
    private func trimEngagementStateIfNeeded() {
        guard noteStats.count > Self.maxNotes else { return }
        let activeIds = Set(notes.map { $0.id }).union(parentNotesCache.keys)
        noteStats = noteStats.filter { activeIds.contains($0.key) }
    }
}
