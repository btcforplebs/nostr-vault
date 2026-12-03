package com.nostrvault.ui.screens.dm

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.DMConversation
import com.nostrvault.service.groups.GroupService

/**
 * The two tabs at the top of Messages (Logen 0ae266b3): Direct holds one-to-one
 * threads and multi-person rooms, Groups holds NIP-29 relay groups.
 */
enum class MessagesTab(val label: String) {
    DIRECT("Direct"),
    GROUPS("Groups");

    companion object {
        fun fromSaved(name: String?): MessagesTab = entries.firstOrNull { it.name == name } ?: DIRECT
    }
}

/** What decides each tab's unread dot. Pure, so it is unit tested. */
object MessagesTabUnread {
    /** Direct has a dot while any inbox thread or room has an unread message (Requests don't count). */
    fun direct(inbox: List<DMConversation>): Boolean = inbox.any { it.unreadCount > 0 }

    /** The newest message someone else sent, or null when there is none. */
    fun newestFromOthers(state: GroupService.GroupState?): Long? =
        state?.messages?.filter { !it.isFromMe }?.maxOfOrNull { it.createdAt }

    /** The newest message of any sender: what opening the group has read up to. */
    fun newest(state: GroupService.GroupState?): Long =
        state?.messages?.maxOfOrNull { it.createdAt } ?: 0L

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
 * The picked tab and each group's read mark, on this device only. Marks are per
 * account, so switching accounts never carries one account's reads to another.
 */
class MessagesTabPrefs(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    var tab: MessagesTab
        get() = MessagesTab.fromSaved(prefs.getString(TAB_KEY, null))
        set(value) { prefs.edit().putString(TAB_KEY, value.name).apply() }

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
        private const val TAB_KEY = "tab"
        internal fun markKey(account: String, ref: GroupRef) = "read:$account:${ref.relayUrl}|${ref.groupId}"
    }
}

/** Each group's read mark for [account]: first sight sets one, opening a group moves it to its newest message. */
internal class GroupReadMarks(
    private val prefs: MessagesTabPrefs,
    private val account: String,
    initial: Map<GroupRef, Long>,
) {
    var marks by androidx.compose.runtime.mutableStateOf(initial)
        private set

    fun add(new: Map<GroupRef, Long>) {
        if (new.isEmpty()) return
        prefs.setMarks(account, new)
        marks = marks + new
    }

    fun markRead(ref: GroupRef, state: GroupService.GroupState?) =
        add(mapOf(ref to maxOf(MessagesTabUnread.newest(state), marks[ref] ?: 0L)))
}

@Composable
internal fun rememberGroupReadMarks(
    prefs: MessagesTabPrefs,
    account: String,
    entries: List<GroupList10009.Entry>,
    states: Map<GroupRef, GroupService.GroupState>,
): GroupReadMarks {
    val refs = entries.map { it.ref }
    val marks = androidx.compose.runtime.remember(account, refs) { GroupReadMarks(prefs, account, prefs.marks(account, refs)) }
    androidx.compose.runtime.LaunchedEffect(marks, states) {
        marks.add(MessagesTabUnread.baselines(entries, states, marks.marks))
    }
    return marks
}
