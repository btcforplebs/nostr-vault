package com.nostrvault.ui.screens.dm

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.DMConversation
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText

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

/** Direct | Groups, a segmented control under the header, with a dot on a tab that has unread. */
@Composable
internal fun MessagesTabBar(
    selected: MessagesTab,
    directUnread: Boolean,
    groupsUnread: Boolean,
    onSelect: (MessagesTab) -> Unit,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(SecondaryGroupedBg)
            .padding(4.dp),
    ) {
        MessagesTab.entries.forEach { tab ->
            val unread = if (tab == MessagesTab.DIRECT) directUnread else groupsUnread
            MessagesTabButton(tab, tab == selected, unread, Modifier.weight(1f)) { onSelect(tab) }
        }
    }
}

@Composable
private fun MessagesTabButton(tab: MessagesTab, isSelected: Boolean, unread: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
        modifier = modifier
            .clip(RoundedCornerShape(9.dp))
            .background(if (isSelected) colors.primary else Color.Transparent)
            .clickable(role = Role.Tab, onClick = onClick)
            .semantics(mergeDescendants = true) {
                this.selected = isSelected
                contentDescription = if (unread) "${tab.label}, unread" else tab.label
            }
            .padding(vertical = 8.dp),
    ) {
        Text(
            tab.label,
            color = if (isSelected) OnAccent else SecondaryText,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
        )
        if (unread) {
            Spacer(Modifier.width(6.dp))
            Box(
                Modifier
                    .size(8.dp)
                    .background(if (isSelected) OnAccent else colors.primary, CircleShape),
            )
        }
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
