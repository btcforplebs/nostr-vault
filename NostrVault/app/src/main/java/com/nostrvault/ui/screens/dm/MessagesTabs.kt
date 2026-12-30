package com.nostrvault.ui.screens.dm

import android.content.Context
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupService

/** What decides what is unread in Messages. Pure, so it is unit tested. */
object MessagesTabUnread {
    /**
     * The newest message someone else sent, or null when there is none.
     * A group's messages are oldest first (GroupTimeline), so this reads from
     * the end instead of scanning them all: it runs for every group on every
     * groups state change.
     */
    fun newestFromOthers(state: GroupService.GroupState?): Long? =
        state?.messages?.lastOrNull { !it.isFromMe }?.createdAt

    /** The newest message of any sender: what opening the group has read up to. The last one (oldest first). */
    fun newest(state: GroupService.GroupState?): Long =
        state?.messages?.lastOrNull()?.createdAt ?: 0L

    /**
     * Groups with a message from someone else newer than what was read here.
     * A group with no mark yet is not unread: its first sight sets the mark ([baselines]).
     */
    fun unreadGroups(
        entries: List<GroupList10009.Entry>,
        states: Map<GroupRef, GroupService.GroupState>,
        marks: Map<GroupRef, Long>,
    ): Set<GroupRef> = entries.mapNotNull { entry ->
        val mark = marks[entry.ref] ?: return@mapNotNull null
        val newest = newestFromOthers(states[entry.ref]) ?: return@mapNotNull null
        entry.ref.takeIf { newest > mark }
    }.toSet()

    /**
     * Marks for groups seen for the first time, once their history has loaded,
     * so updating the app (or joining on another device) doesn't light every group up.
     */
    fun baselines(
        entries: List<GroupList10009.Entry>,
        states: Map<GroupRef, GroupService.GroupState>,
        marks: Map<GroupRef, Long>,
    ): Map<GroupRef, Long> = entries.mapNotNull { entry ->
        if (entry.ref in marks) return@mapNotNull null
        val state = states[entry.ref]?.takeIf { it.loaded } ?: return@mapNotNull null
        entry.ref to newest(state)
    }.toMap()
}

/**
 * Each group's read mark, on this device only. Marks are per
 * account, so switching accounts never carries one account's reads to another.
 */
class MessagesTabPrefs(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun marks(account: String, refs: List<GroupRef>): Map<GroupRef, Long> = refs.mapNotNull { ref ->
        val key = markKey(account, ref)
        if (prefs.contains(key)) ref to prefs.getLong(key, 0L) else null
    }.toMap()

    fun setMarks(account: String, marks: Map<GroupRef, Long>) {
        if (marks.isEmpty()) return
        val edit = prefs.edit()
        marks.forEach { (ref, at) -> edit.putLong(markKey(account, ref), at) }
        edit.apply()
    }

    companion object {
        private const val PREFS = "nv_messages_tabs"
        internal fun markKey(account: String, ref: GroupRef) = "read:$account:${ref.relayUrl}|${ref.groupId}"
    }
}
