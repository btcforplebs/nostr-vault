package com.nostrvault.ui.screens

/**
 * The Vault list's since-last-visit mark (V-D6). Arriving keeps the account's
 * last visit time, so lines newer than it show as unread; arriving and leaving
 * both move that account's mark to now. An account switch while the list is
 * on screen leaves the old account (seen up to now) and arrives at the new one,
 * so its new lines are marked; off screen it only clears the mark, and the next
 * visit sets it. Before, a switch on screen dropped every new-row mark and
 * never moved the new account's seen time. Apple twin: V-A8.
 *
 * [markSeen] moves [hex]'s mark to `now` and returns the mark it replaced (0 for a first visit).
 */
class VaultVisitMark(private val markSeen: (hex: String, now: Long) -> Long) {
    var inSight = false
        private set

    /** Lines newer than this (seconds) are unread; [Long.MAX_VALUE] marks nothing. */
    var unreadSince = Long.MAX_VALUE
        private set

    fun visit(owner: String, arriving: Boolean, now: Long) {
        inSight = arriving
        if (owner.isEmpty()) return
        val last = markSeen(owner, now)
        // A first visit marks nothing: everything would be "new".
        if (arriving) unreadSince = if (last > 0) last else now
    }

    fun switched(from: String, to: String, now: Long) {
        unreadSince = Long.MAX_VALUE
        if (!inSight) return
        if (from.isNotEmpty() && from != to) markSeen(from, now)
        visit(to, arriving = true, now = now)
    }
}
