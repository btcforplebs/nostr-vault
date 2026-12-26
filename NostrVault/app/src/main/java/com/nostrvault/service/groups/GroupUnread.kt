package com.nostrvault.service.groups

import android.content.Context
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.screens.dm.MessagesTabPrefs
import com.nostrvault.ui.screens.dm.MessagesTabUnread
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Which joined groups have a message from someone else newer than what was
 * read on this device (Logen 283d8461). The Messages tab's dot (with DM
 * unread), the Groups tab's dot, the inbox rows, the dock menu and the group
 * alerts all read it here, so a group read from a notification is read
 * everywhere.
 *
 * Marks are per account, on this device only (MessagesTabPrefs). A loaded
 * group with no mark yet gets one at its newest message, here at app level
 * rather than when Messages first opens, so updating the app or joining on
 * another device lights nothing, yet the dock dot works before Messages is
 * ever opened. The chat on screen ([opened]) is read as messages arrive.
 * Apple twin: GroupUnreadBadge (Tal).
 */
@Singleton
class GroupUnread internal constructor(
    private val groups: GroupService,
    private val loadMarks: (account: String, refs: List<GroupRef>) -> Map<GroupRef, Long>,
    private val saveMarks: (account: String, marks: Map<GroupRef, Long>) -> Unit,
    main: CoroutineDispatcher,
    /** Groups muted right now (GroupMute): unread in their rows, out of [any]. */
    private val muted: StateFlow<Set<GroupRef>> = MutableStateFlow(emptySet()),
) {
    @Inject constructor(@ApplicationContext context: Context, groups: GroupService, mute: GroupMute) :
        this(groups, MessagesTabPrefs(context), Dispatchers.Main.immediate, mute.muted)

    private constructor(groups: GroupService, prefs: MessagesTabPrefs, main: CoroutineDispatcher, muted: StateFlow<Set<GroupRef>>) :
        this(groups, prefs::marks, prefs::setMarks, main, muted)

    private val scope = CoroutineScope(SupervisorJob() + main)
    private var account: String? = null

    private val _marks = MutableStateFlow<Map<GroupRef, Long>>(emptyMap())
    /** Each group's read mark for the active account: the created_at read up to. */
    val marks: StateFlow<Map<GroupRef, Long>> = _marks.asStateFlow()

    private val _unread = MutableStateFlow<Set<GroupRef>>(emptySet())
    /** Joined groups with unread messages from others. */
    val unread: StateFlow<Set<GroupRef>> = _unread.asStateFlow()

    private val _any = MutableStateFlow(false)
    /**
     * Any group unread that isn't muted: the Messages tab's dot, with DM unread.
     * Changes only when the answer does.
     */
    val any: StateFlow<Boolean> = _any.asStateFlow()

    private val _open = MutableStateFlow<GroupRef?>(null)
    /** The group chat on screen, read as it arrives and never alerted for. */
    val open: StateFlow<GroupRef?> = _open.asStateFlow()

    init {
        scope.launch {
            combine(groups.entries, groups.states, _open) { entries, states, open -> Triple(entries, states, open) }
                .collect { (entries, states, open) -> refresh(entries, states, open) }
        }
        scope.launch { muted.collect { publish(groups.entries.value, groups.states.value) } }
    }

    /** [ref]'s chat is on screen. */
    fun opened(ref: GroupRef) { _open.value = ref }

    /** [ref]'s chat left the screen (only if it is still the one marked open). */
    fun closed(ref: GroupRef) { _open.compareAndSet(ref, null) }

    /** [ref] was opened from a row or the dock menu: read up to its newest message. */
    fun markRead(ref: GroupRef) {
        val newest = MessagesTabUnread.newest(groups.states.value[ref])
        if (newest > (_marks.value[ref] ?: -1L)) add(mapOf(ref to newest))
        publish(groups.entries.value, groups.states.value)
    }

    private fun refresh(entries: List<GroupList10009.Entry>, states: Map<GroupRef, GroupService.GroupState>, open: GroupRef?) {
        val acct = groups.account
        if (acct != account) {
            account = acct
            _marks.value = emptyMap()
        }
        val missing = entries.map { it.ref }.filter { it !in _marks.value }
        if (missing.isNotEmpty() && acct.isNotEmpty()) {
            val stored = loadMarks(acct, missing)
            if (stored.isNotEmpty()) _marks.value = _marks.value + stored
        }
        add(newMarks(entries, states, _marks.value, open))
        publish(entries, states)
    }

    private fun add(new: Map<GroupRef, Long>) {
        val acct = account ?: return
        if (new.isEmpty() || acct.isEmpty()) return
        saveMarks(acct, new)
        _marks.value = _marks.value + new
    }

    private fun publish(entries: List<GroupList10009.Entry>, states: Map<GroupRef, GroupService.GroupState>) {
        val next = MessagesTabUnread.unreadGroups(entries, states, _marks.value)
        if (next != _unread.value) _unread.value = next
        val any = anyAlerting(next, muted.value)
        if (any != _any.value) _any.value = any
    }

    companion object {
        /** How many messages from others came after [mark], for "3 new" on the group's page. */
        fun newCount(messages: List<GroupMessage>, mark: Long?): Int =
            if (mark == null) 0 else messages.count { !it.isFromMe && it.createdAt > mark }

        /** The Messages dot's group half: an unread group that isn't muted. */
        fun anyAlerting(unread: Set<GroupRef>, muted: Set<GroupRef>): Boolean = unread.any { it !in muted }

        /**
         * The marks one pass sets: a first mark for each loaded group without
         * one, and the open chat moved up to its newest message. Pure, unit tested.
         */
        fun newMarks(
            entries: List<GroupList10009.Entry>,
            states: Map<GroupRef, GroupService.GroupState>,
            marks: Map<GroupRef, Long>,
            open: GroupRef?,
        ): Map<GroupRef, Long> {
            val first = MessagesTabUnread.baselines(entries, states, marks)
            val reading = open?.takeIf { ref -> entries.any { it.ref == ref } }?.let { ref ->
                val newest = MessagesTabUnread.newest(states[ref])
                val mark = first[ref] ?: marks[ref]
                if (mark != null && newest > mark) mapOf(ref to newest) else null
            }.orEmpty()
            return first + reading
        }
    }
}
