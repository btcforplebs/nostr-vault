import Foundation
import Combine
import SwiftUI

extension FeedService {
    /// The active account's npub, the key its snapshots and files are named
    /// by: the main account's npub when no other account is active, "" while
    /// there is no account. Never a shared "owner" key, which outlived a
    /// factory reset into the next account (FeedAccountKey).
    func currentSnapshotKey() -> String {
        let config = ConfigService.shared.config
        return FeedAccountKey.key(activeNpub: config.activeAccountNpub, ownerNpub: config.ownerNpub)
    }

    /// Takes the account set up after a reset (or on a fresh install) as the
    /// one the feed is saved for. A first account is no account switch.
    func adoptFirstAccountIfNeeded() {
        guard loadedSnapshotNpub.isEmpty else { return }
        let key = currentSnapshotKey()
        guard !key.isEmpty else { return }
        loadedSnapshotNpub = key
        loadInteractionState(forKey: key)
        FollowingBackupService.shared.loadSnapshots(forAccountKey: key)
    }

    /// The feed's newest notes and the posts still waiting to be shown.
    private func notesForSnapshot() -> [FeedNote] {
        AccountFeedSnapshot.notesToSave(notes, waiting: pendingNotes + noteBuffer)
    }

    private var liveTimestampForSnapshot: Int64 {
        AccountFeedSnapshot.liveTimestamp(of: feedMode, lastEvent: lastEventTimestamp, unfinishedSince: unfinishedSince)
    }

    /// The time the running load began at (0: the full first window), nil once
    /// it has finished: every relay answered and the posts are merged
    /// (`finishFeedLoad`), or 20 s passed, so a dead relay can't hold it open.
    /// Never past the feed's own time: just after a tab switch the timer is
    /// still the last tab's.
    var unfinishedSince: Int64? {
        // A refresh still waiting for contacts: the feed was changed (Media's
        // Following / Global), and the posts and time are the old one's.
        if refreshQueuedForMode != nil { return 0 }
        guard feedLoadingTimeout?.isValid == true else { return nil }
        return min(subscriptionRoundSince, lastEventTimestamp)
    }

    /// The feed on screen, or about to be, as snapshots name it.
    private var feedForSnapshot: String {
        AccountFeedSnapshot.feedId(feedMode, media: mediaFeedMode, articles: articlesFeedMode, polls: pollsFeedMode)
    }

    /// Capture the current published feed state into `accountSnapshots[key]`.
    /// Bounded (`AccountFeedSnapshot.maxNotes`) so re-switching is cheap; full
    /// backfill comes from the top-up subscription that runs immediately after.
    func captureSnapshot(forKey key: String) {
        // Leaving an account before its feed loaded has nothing worth keeping,
        // and writing it would replace that account's last good snapshot — in
        // memory and on disk — with an empty one that later restores as a
        // blank feed.
        guard !key.isEmpty, !notes.isEmpty else { return }
        let snap = AccountFeedSnapshot(
            notes: notesForSnapshot(),
            parentNotesCache: parentNotesCache,
            followedPubkeys: followedPubkeys,
            extendedNetworkPubkeys: extendedNetworkPubkeys,
            noteStats: noteStats,
            likedEventIds: likedEventIds,
            zappedEventIds: zappedEventIds,
            contactListContent: contactListContent,
            contactListPTags: contactListPTags,
            lastFetchedContactCount: lastFetchedContactCount,
            hasAttemptedContactLoad: hasAttemptedContactLoad,
            capturedAt: Date(),
            liveEventTimestamp: liveTimestampForSnapshot,
            feed: feedForSnapshot
        )
        accountSnapshots[key] = snap
        saveDiskSnapshot(forKey: key)
    }

    /// Drops every other account's in-memory snapshot (FeedMemoryTrim): an
    /// account switch falls back to the copy captureSnapshot wrote to disk.
    func trimAccountSnapshots() {
        let current = loadedSnapshotNpub.isEmpty ? currentSnapshotKey() : loadedSnapshotNpub
        for key in FeedMemoryTrim.accountSnapshotKeysToDrop(Array(accountSnapshots.keys), current: current) {
            accountSnapshots.removeValue(forKey: key)
        }
    }

    /// Restore a previously captured snapshot into published state. Returns
    /// true if a snapshot existed and was restored.
    @discardableResult
    func restoreSnapshot(forKey key: String) -> Bool {
        guard let snap = accountSnapshots[key] else { return false }
        clearNoteLookupState()
        notes = withoutDeletedNotes(snap.notes)
        parentNotesCache = withoutDeletedNotes(snap.parentNotesCache)
        followedPubkeys = snap.followedPubkeys
        extendedNetworkPubkeys = snap.extendedNetworkPubkeys
        seenIds = snap.seenIds
        noteStats = snap.noteStats
        likedEventIds = snap.likedEventIds
        zappedEventIds = snap.zappedEventIds
        // Which emoji went with each like, and which notes this account
        // reposted, live only in the account's file.
        let saved = EngagementTracker.loadInteractionState(forKey: key)
        myReactions = saved.myReactions
        retractedReactionIds = saved.retractedReactionIds
        repostedEventIds = saved.repostedEventIds
        contactListContent = snap.contactListContent
        contactListPTags = snap.contactListPTags
        lastFetchedContactCount = snap.lastFetchedContactCount
        hasAttemptedContactLoad = snap.hasAttemptedContactLoad
        lastEventTimestamp = AccountFeedSnapshot.resumeTimestamp(
            snap.notes, live: snap.liveEventTimestamp, savedFrom: snap.feed, opening: feedForSnapshot)
        pendingNotes.removeAll()
        noteBuffer.removeAll()
        recomputeFilteredNotes()
        return true
    }

    /// Drops what no snapshot carries: thread replies (with their fetches in
    /// flight), the referenced-note lookups and their "unavailable" answers,
    /// and Popular's scores. Every account change goes through here, restored
    /// or cold, so none of it reaches the next account's feed.
    private func clearNoteLookupState() {
        fetchingNoteIds.removeAll()
        fetchingNoteTimestamps.removeAll()
        noteFetchQueue.removeAll()
        noteFetchTimer?.invalidate()
        noteFetchTimer = nil
        noteFetchPasses.removeAll()
        if !unavailableNoteIds.isEmpty { unavailableNoteIds.removeAll() }
        popularNoteScores.removeAll()
        resetFeedThreadReplies()
    }

    /// Reset just the in-memory published feed state (does not touch snapshots).
    /// Used before a cold load when no snapshot exists for the new account.
    func clearInMemoryFeedState() {
        followedPubkeys.removeAll()
        extendedNetworkPubkeys.removeAll()
        notes.removeAll()
        parentNotesCache.removeAll()
        parentNotesCacheTrimAt = 500
        processingQueue.async { [bgAccumulator] in bgAccumulator.resetParentFetchClaims() }
        pendingNotes.removeAll()
        noteBuffer.removeAll()
        seenIds.removeAll()
        clearNoteLookupState()
        noteStats.removeAll()
        loadingDvmFeeds.removeAll()
        likedEventIds.removeAll()
        myReactions.removeAll()
        retractedReactionIds.removeAll()
        repostedEventIds.removeAll()
        zappedEventIds.removeAll()
        contactListContent = ""
        contactListPTags.removeAll()
        lastFetchedContactCount = 0
        ownContactListCreatedAt = 0
        ownContactListAccountKey = ""
        hasAttemptedContactLoad = false
        accountFollowsRestored = false
        contactListConfirmed = false
        pendingFollowActions.removeAll()
        FollowNotificationManager.shared.clearPending()
        lastEventTimestamp = 0
        recomputeFilteredNotes()
    }

    // MARK: - Disk Snapshot Persistence

    private nonisolated static func diskSnapshotURL(forKey key: String) -> URL {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Haven")
        }
        let havenDir = appSupport.appendingPathComponent("Haven", isDirectory: true)
        try? FileManager.default.createDirectory(at: havenDir, withIntermediateDirectories: true)
        let safeKey = key.replacingOccurrences(of: "/", with: "_")
        return havenDir.appendingPathComponent("feed_snapshot_\(safeKey).json")
    }

    private func saveDiskSnapshot(forKey key: String) {
        guard !key.isEmpty else { return }
        let saved = notesForSnapshot()
        let disk = DiskFeedSnapshot(
            notes: saved,
            followedPubkeys: followedPubkeys,
            extendedNetworkPubkeys: extendedNetworkPubkeys,
            noteStats: noteStats,
            contactListContent: contactListContent,
            contactListPTags: contactListPTags,
            lastFetchedContactCount: lastFetchedContactCount,
            capturedAt: Date(),
            lastEventTimestamp: AccountFeedSnapshot.resumeTimestamp(saved, live: liveTimestampForSnapshot),
            ownContactListCreatedAt: ownContactListCreatedAt,
            feed: feedForSnapshot
        )
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(disk) {
                // Atomic: the timer, backgrounding and an account switch can
                // write at once, and a torn file decodes as nothing, a cold
                // load instead of the instant restore. Now also the only copy
                // of an account whose memory snapshot was trimmed.
                try? data.write(to: Self.diskSnapshotURL(forKey: key), options: .atomic)
            }
        }
    }

    private func loadDiskSnapshot(forKey key: String) -> DiskFeedSnapshot? {
        guard !key.isEmpty else { return nil }
        let url = Self.diskSnapshotURL(forKey: key)
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(DiskFeedSnapshot.self, from: data) else {
            return nil
        }
        // Expire stale snapshots.
        if snap.capturedAt.timeIntervalSinceNow < -DiskFeedSnapshot.maxAge { return nil }
        return snap
    }

    func diskSnapshotExists(forKey key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let url = Self.diskSnapshotURL(forKey: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        // Quick check: if file exists and isn't expired, we have a snapshot.
        // Don't decode the entire snapshot here — just check modification date.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return false
        }
        return modDate.timeIntervalSinceNow >= -DiskFeedSnapshot.maxAge
    }

    /// Apply an on-disk snapshot for `key` into the published feed state.
    /// Mirrors the in-memory `restoreSnapshot` but sources from disk. Returns
    /// true when a (non-stale) snapshot existed and was applied. Does NOT start
    /// any relay traffic — the caller decides whether to top up or cold-load.
    @discardableResult
    func applyDiskSnapshot(forKey key: String) -> Bool {
        // Builds before captureSnapshot refused an empty feed wrote empty
        // snapshots to disk; applied, they show a blank feed with no loading
        // state. Treat one as missing so the caller loads the account instead.
        guard let diskSnap = loadDiskSnapshot(forKey: key), !diskSnap.notes.isEmpty else { return false }
        notes = withoutDeletedNotes(diskSnap.notes)
        LoadTiming.feedPublished(count: notes.count, via: "snapshot")
        clearNoteLookupState()
        // The disk snapshot carries neither of these. Left alone, an account
        // switch keeps the previous account's parent notes and its "contact
        // list was loaded" answer.
        if !parentNotesCache.isEmpty { parentNotesCache.removeAll() }
        parentNotesCacheTrimAt = 500
        processingQueue.async { [bgAccumulator] in bgAccumulator.resetParentFetchClaims() }
        if hasAttemptedContactLoad { hasAttemptedContactLoad = false }
        followedPubkeys = diskSnap.followedPubkeys
        accountFollowsRestored = !followedPubkeys.isEmpty
        extendedNetworkPubkeys = diskSnap.extendedNetworkPubkeys
        if !diskSnap.extendedNetworkPubkeys.isEmpty {
            extendedNetworkComputedAt = diskSnap.capturedAt
        }
        noteStats = diskSnap.noteStats
        contactListContent = diskSnap.contactListContent
        contactListPTags = diskSnap.contactListPTags
        lastFetchedContactCount = diskSnap.lastFetchedContactCount
        ownContactListCreatedAt = diskSnap.ownContactListCreatedAt ?? 0
        ownContactListAccountKey = key
        seenIds = Set(diskSnap.notes.map { $0.id })
        lastEventTimestamp = AccountFeedSnapshot.resumeTimestamp(
            diskSnap.notes, live: diskSnap.lastEventTimestamp, savedFrom: diskSnap.feed, opening: feedForSnapshot)
        pendingNotes.removeAll()
        noteBuffer.removeAll()
        loadInteractionState(forKey: key)
        recomputeFilteredNotes()
        return true
    }

    /// Cold-launch restore. When the feed is empty (fresh process) and a
    /// non-stale disk snapshot exists for the active account, restore it so the
    /// user sees their previous feed instantly. Returns true when restored — the
    /// caller should then run `topUpFromRelays()` to stream newer notes on top
    /// without a full reload. Returns false on first-ever launch (no snapshot),
    /// where the caller should fall back to `refresh()`.
    @discardableResult
    func restoreFromDiskIfAvailable() -> Bool {
        guard notes.isEmpty else { return false }
        let key = currentSnapshotKey()
        loadedSnapshotNpub = key
        return applyDiskSnapshot(forKey: key)
    }

    /// Restore the cached feed at launch, before the relay is ready.
    ///
    /// Everything here is a local read — a disk snapshot, or the follow set from
    /// the following backup. None of it needs a relay, and holding it back until
    /// `isReadyForConnections` (three seconds after the relay reports running) is
    /// what made every launch flash an empty Following feed with a Refresh
    /// button. Subscribing is still the readiness sink's job.
    func prewarmFromCache() {
        guard !didRestoreCachedFeed, !didStartInitialLoad, !isPaused, !feedMode.isLocalDvm else { return }

        if restoreFromDiskIfAvailable() {
            didRestoreCachedFeed = true
            return
        }

        // No cached notes, but a known follow set still turns the launch screen
        // from an accusation into a feed that is merely still filling.
        guard followedPubkeys.isEmpty,
              let backup = FollowingBackupService.shared.snapshots.last,
              !backup.pubkeys.isEmpty else { return }
        contactListPTags = backup.pTags
        followedPubkeys = backup.pubkeys
        contactListContent = backup.contactListContent
        lastFetchedContactCount = backup.pubkeys.count
    }

    /// Persist the current feed to disk so the next cold launch can restore it
    /// instantly (see `restoreFromDiskIfAvailable`). Call from app background /
    /// terminate hooks while notes are still in memory. No-op when the feed is
    /// empty. The actual encode + write runs off the main thread.
    func persistCurrentSnapshot() {
        guard !notes.isEmpty else { return }
        // Discover also keeps its own tab cache on disk. Popular saves when a
        // compute lands: capturing it here would re-date an old ranking and
        // put off its recompute.
        if feedMode == .discovery { captureModeCache(for: .discovery) }
        let key = loadedSnapshotNpub.isEmpty ? currentSnapshotKey() : loadedSnapshotNpub
        saveDiskSnapshot(forKey: key)
    }
}
