package com.nostrvault.ui.navigation

/**
 * The Messages tab's dot (Logen 283d8461): an unread DM or room, or any joined
 * group with unread messages. Requests never count (DMService keeps them out of
 * the DM count). Apple twin: the dock's DMUnreadBadge || GroupUnreadBadge.
 */
object MessagesDot {
    fun lit(unreadDMs: Int, anyGroupUnread: Boolean): Boolean = unreadDMs > 0 || anyGroupUnread
}
