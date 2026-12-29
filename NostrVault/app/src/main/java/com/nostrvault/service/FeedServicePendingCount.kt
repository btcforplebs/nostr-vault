package com.nostrvault.service

import com.nostrvault.data.model.DiscoveryReach
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedThread
import com.nostrvault.data.model.FeedThreadGrouping
import com.nostrvault.data.model.FeedThreadMemo
import com.nostrvault.data.model.FeedThreadReplies
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged

/** The posts held back behind the New Posts pill, as the feed on screen sees them. */
data class PendingPosts(
    /** Waiting posts this feed shows: what Auto-load lets in. */
    val waiting: Int = 0,
    /** Rows or thread cards a tap adds to this view: the pill's number. */
    val adds: Int = 0,
) {
    companion object {
        val NONE = PendingPosts()
    }
}

/**
 * [notes] as Threaded View's cards. [fetchedReplies] are Global's and the
 * computed feeds' replies, which the note list doesn't carry.
 */
internal fun FeedService.groupIntoThreads(
    notes: List<FeedNote>,
    fetchedReplies: Map<String, FeedNote>,
    memo: FeedThreadMemo,
): List<FeedThread> {
    val blocked = blockedHexForActiveAccount()
    val mutes = feedMuteCheck()
    val fetchesReplies = FeedThreadReplies.fetchesReplies(_feedMode.value)
    val pool = if (fetchesReplies) {
        // Fetched replies skip the feed filter: a muted one goes here.
        FeedThreadReplies.attach(notes, fetchedReplies.values.filterNot(mutes::hides), blocked)
    } else {
        notes
    }
    return FeedThreadGrouping.withoutBlocked(
        FeedThreadGrouping.build(pool, keepFeedOrder = fetchesReplies, memo = memo) { id ->
            // A blocked author's or muted post is never pulled in as context.
            findNote(id)?.takeIf { it.pubkey !in blocked && !mutes.hides(it) }
        },
        blocked,
        mutes::hides,
    ) { id -> findNote(id) }
}

/**
 * How many of [pending] a tap on the pill adds to the feed and view on screen
 * (Logen 2026-12-29). Filtered exactly as the feed is, so a post this feed
 * hides is not counted, nor one already in the list. In Threaded View
 * ([threaded]) a post whose card is up already, pulled in by a reply, adds none.
 */
internal fun FeedService.countPendingPosts(pending: List<FeedNote>, threaded: Boolean, memo: FeedThreadMemo): PendingPosts {
    if (pending.isEmpty()) return PendingPosts.NONE
    val listed = _notes.value
    val ids = pending.mapTo(HashSet()) { it.id }
    for (note in listed) ids.remove(note.id)
    val fresh = pending.filter { it.id in ids }
    if (fresh.isEmpty()) return PendingPosts.NONE

    val config = configStore.config.value
    val blocked = blockedHexForActiveAccount()
    val mode = _feedMode.value
    val shown = when (mode) {
        FeedMode.MEDIA -> filterForMediaGrid(fresh, config, blocked)
        // These ration or page the whole list, so new posts are judged beside the rest of it.
        in DiscoveryReach.modes -> firstPages(filterForCurrentFeed(fresh + listed, config, blocked)).filter { it.id in ids }
        else -> filterForCurrentFeed(fresh, config, blocked)
    }
    // A bare repost of a post your mute list hides is drawn as nothing.
    val mutes = feedMuteCheck()
    val originals = _parentNotesCache.value
    val drawn = shown.filterNot { note ->
        note.isBareRepost && originals[note.repostedEventId]?.takeIf { it.kind != 6 }?.let(mutes::hides) == true
    }
    if (!threaded || drawn.isEmpty()) return PendingPosts(waiting = shown.size, adds = drawn.size)

    // A waiting post is never a reply, so it starts a card of its own unless that card is up.
    val cards = groupIntoThreads(_filteredNotes.value, emptyMap(), memo).mapTo(HashSet()) { it.rootId }
    return PendingPosts(waiting = shown.size, adds = drawn.count { it.id !in cards })
}

/**
 * [countPendingPosts], counted again whenever its answer can change: a post
 * arrives, the feed is filtered again ([FeedService.filterPasses]: another
 * feed, scope, follow or trust set), a setting or the layout changes, or a
 * thread's start loads ([threadStarts]).
 */
internal fun FeedService.pendingPosts(threaded: Flow<Boolean>, threadStarts: Flow<Set<String>>): Flow<PendingPosts> {
    val memo = FeedThreadMemo()
    // Only the originals of waiting bare reposts matter here, not every parent that loads.
    val pending = combine(_pendingNotes, _parentNotesCache) { waiting, originals ->
        waiting to waiting.mapNotNullTo(HashSet()) { n -> n.repostedEventId?.takeIf { n.isBareRepost && it in originals } }
    }.distinctUntilChanged()
    return combine(pending, filterPasses, configStore.config, threaded, threadStarts) { (waiting, _), _, _, cards, _ ->
        countPendingPosts(waiting, cards, memo)
    }.distinctUntilChanged()
}
