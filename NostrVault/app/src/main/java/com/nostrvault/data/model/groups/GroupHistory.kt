package com.nostrvault.data.model.groups

import com.nostrvault.service.DMPageCursor

/**
 * How far back a group's messages have been read from its relay, and the page
 * being asked for now. The relay's first answer is its newest messages only.
 * Plain Kotlin, so unit tests can run it. Apple twin: GroupHistory.swift.
 *
 * What is still to be read is a list of stretches: each starts at a time and
 * goes down to where the messages we have begin again. Which messages we
 * happen to have says nothing about that: one of a page that was cut short, or
 * your own written offline, can sit in the middle of what is missing.
 */
internal class GroupHistory {
    /** [floor] null: down to the group's first message. */
    private class Stretch(val floor: Long?, until: Long) { val walk = DMPageCursor(since = floor, until = until) }

    /**
     * Oldest first. More were missed while the connection was down than the
     * relay sent at once: one more stretch, on top of any still unread.
     */
    private val unread = ArrayList<Stretch>()
    private var reachedStart = false
    private var page: Stretch? = null
    private var pages = 0

    /** The open REQ since its last EOSE. */
    private var live = DMPageCursor()
    private var liveNewest: Long? = null
    /** Everything up to here has been read, or is in [unread]. */
    private var newest: Long? = null
    /** This connection's answer is in: what comes now is new. */
    private var answered = false

    val asking: Boolean get() = page != null
    /** Messages between two we have are missing. */
    val hasGap: Boolean get() = unread.lastOrNull()?.floor != null

    // ── The open REQ ─────────────────────────────────────────────────────

    /** The connection dropped: the REQ is asked again on the next one. */
    fun lineDropped() {
        // Up to here nothing was missed. An answer that was cut short says nothing about what is older than it.
        val seen = liveNewest
        if (answered && seen != null) newest = maxOf(newest ?: seen, seen)
        answered = false
        startLive()
        gaveUp()
    }

    /** [now]: a clock that runs ahead must not hide what comes after it. */
    fun liveArrived(id: String, at: Long, now: Long) {
        live.arrived(id, at)
        liveNewest = maxOf(liveNewest ?: 0, minOf(at, now))
    }

    /** EOSE of the open REQ. True when messages are missing between its page and ours. */
    fun liveEnded(): Boolean {
        val top = liveNewest
        val walk = live
        startLive()
        answered = true
        if (top == null) return hasGap
        val before = newest
        newest = maxOf(before ?: top, top)
        walk.pageEnded()
        val until = walk.until?.takeIf { !walk.finished } ?: return hasGap
        if (before != null) {
            if (top > before && until >= before) {
                unread += Stretch(before, until)
                pages = 0
            }
        } else if (unread.isEmpty()) {
            unread += Stretch(null, until)
        }
        return hasGap
    }

    private fun startLive() {
        live = DMPageCursor()
        liveNewest = null
    }

    // ── Older pages ──────────────────────────────────────────────────────

    /**
     * The `until` of the next page: gaps first, the newest one before any.
     * [oldest]: the oldest message held, for when the open REQ hasn't said
     * where to start.
     */
    fun ask(oldest: Long): Long {
        if (unread.isEmpty()) unread += Stretch(null, oldest)
        return unread.last().also { page = it }.walk.until ?: oldest
    }

    fun arrived(id: String, at: Long) { page?.walk?.arrived(id, at) }

    enum class Next { NOTHING_OLDER, MAY_HAVE_OLDER, ASK_NOW }

    /** EOSE of the page. */
    fun ended(): Next {
        val read = page ?: return Next.MAY_HAVE_OLDER
        page = null
        pages++
        read.walk.pageEnded()
        if (read.walk.finished) {
            if (read.floor == null) reachedStart = true
            unread.remove(read)
        }
        if (hasGap && pages < MOST_GAP_PAGES) return Next.ASK_NOW
        pages = 0
        return if (unread.isEmpty() && reachedStart) Next.NOTHING_OLDER else Next.MAY_HAVE_OLDER
    }

    /** No answer, or a refusal: the same page can be asked for again. */
    fun gaveUp() {
        page?.walk?.pageCut()
        page = null
    }

    private companion object {
        /** Without a break, for a relay that makes up messages without end. The reader's scrolling goes on from there. */
        const val MOST_GAP_PAGES = 50
    }
}
