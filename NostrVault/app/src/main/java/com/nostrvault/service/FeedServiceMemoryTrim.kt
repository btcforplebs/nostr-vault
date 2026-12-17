package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import kotlin.concurrent.withLock

/**
 * The feed's answer to the app going to the background and to memory
 * pressure. Before this, onTrimMemory trimmed only media, Coil and Go: the
 * feed kept every tab's list, up to [FeedService.MAX_FEED_NOTES] notes and
 * every threaded reply, so the low memory killer took the whole process in
 * the background. iOS: `FeedService.trimForBackground` /
 * `trimForMemoryWarning` (#3845).
 */
internal object FeedMemoryTrim {
    /** Tab copies kept after the pause grace: the newest ones still young enough to show. */
    const val BACKGROUND_MODE_CACHE_KEEP = 3

    /**
     * Notes left in memory under memory pressure. Older ones come back only
     * by scrolling back: the next snapshot saves these 500.
     */
    const val NOTES_KEPT_UNDER_PRESSURE = 500

    /**
     * The feed, once it has paused (pauseFeedImpl). onTrimMemory reaches it
     * through here rather than by injection, so a process that never showed
     * the feed (the relay's foreground service alone) does not build one just
     * to trim it.
     */
    @Volatile
    internal var paused: FeedService? = null

    /**
     * NostrVaultApp.onTrimMemory, on Main. Only background levels (>= 40) do
     * anything. From Android 14 the system sends only UI_HIDDEN and
     * BACKGROUND, and the relay's foreground service may keep the process
     * below 40, so the MODERATE branch runs mainly on Android 13 and older;
     * the pause grace's [trimForBackground] is the path every version takes.
     */
    @Suppress("DEPRECATION")
    fun onTrimMemory(level: Int) {
        val feed = paused ?: return
        when {
            level >= android.content.ComponentCallbacks2.TRIM_MEMORY_MODERATE -> feed.trimForMemoryPressure()
            level >= android.content.ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> feed.trimForBackground()
        }
    }
}

/**
 * Backgrounded past the pause grace, or Android's TRIM_MEMORY_BACKGROUND:
 * keep the few newest tab copies still young enough to show. Memory only;
 * the saved tabs on disk (FeedModeCacheDisk.MODES) stay. Main.
 */
internal fun FeedService.trimForBackground() {
    modeCaches.trim(keep = FeedMemoryTrim.BACKGROUND_MODE_CACHE_KEEP)
}

/**
 * Memory pressure while in the background (TRIM_MEMORY_MODERATE and up):
 * every tab copy goes, the feed keeps only its first
 * [FeedMemoryTrim.NOTES_KEPT_UNDER_PRESSURE] notes, and the threaded replies
 * go (they are asked for again for the notes that stay). Main.
 */
internal fun FeedService.trimForMemoryPressure() {
    modeCaches.trim(keep = 0)
    val notes = _notes.value
    if (notes.size > FeedMemoryTrim.NOTES_KEPT_UNDER_PRESSURE) {
        val kept = notes.take(FeedMemoryTrim.NOTES_KEPT_UNDER_PRESSURE)
        val ids = kept.mapTo(HashSet()) { it.id }
        // A merge in flight sees the list changed under it and merges again onto this one.
        _notes.value = kept
        // Seen = what was kept plus what waits behind the new-posts pill (as
        // the overflow rebuild in FeedServiceNoteBatching keeps): a dropped
        // note can come back from relays, a pending one is not staged twice.
        seenIdsLock.withLock {
            seenIds.clear()
            seenIds.addAll(ids)
            _pendingNotes.value.mapTo(seenIds) { it.id }
        }
        recomputeFilteredNotes()
        if (BuildConfig.DEBUG) Log.d(FeedService.TAG, "trimForMemoryPressure: notes ${notes.size} -> ${kept.size}")
    }
    resetFeedThreadReplies()
}
