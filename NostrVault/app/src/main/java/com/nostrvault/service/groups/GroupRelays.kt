package com.nostrvault.service.groups

import android.content.SharedPreferences
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/** One chat on a group relay, as its row shows it before and after the relay answers. */
data class RelayChat(
    val entry: GroupList10009.Entry,
    val name: String,
    val pictureUrl: String?,
    /** created_at of its newest message; 0 when none is known. */
    val lastAt: Long,
    /** Messages from others past what was read here. */
    val newCount: Int,
    val muted: Boolean,
    /** People in its voice room now. */
    val live: Int,
) {
    val ref: GroupRef get() = entry.ref
}

/** One of the account's group relays, for the row on top of Messages. */
data class RelayChats(
    val url: String,
    val name: String,
    val iconUrl: String?,
    /** The account's chats there, newest activity first. */
    val chats: List<RelayChat>,
) {
    /** What the badge says: muted chats don't call for you. */
    val newCount: Int = chats.sumOf { if (it.muted) 0 else it.newCount }
    val live: Int = chats.sumOf { it.live }

    companion object {
        /** "99+" past two digits. */
        fun countText(count: Int): String = if (count > 99) "99+" else count.toString()
    }
}

/** Sorts the account's chats into their relays. Pure, so it is unit tested. */
object GroupRelayRows {
    /** What this device keeps of a chat to draw its row before its relay answers: never a word of a message. */
    @Serializable
    data class Saved(val name: String = "", val picture: String? = null, val lastAt: Long = 0, val newCount: Int = 0)

    fun key(ref: GroupRef): String = "${ref.relayUrl}|${ref.groupId}"

    fun build(
        entries: List<GroupList10009.Entry>,
        states: Map<GroupRef, GroupService.GroupState>,
        marks: Map<GroupRef, Long>,
        muted: Set<GroupRef>,
        pages: Map<String, RelayPageStore.Entry>,
        saved: Map<String, Saved>,
    ): List<RelayChats> = entries
        .map { chat(it, states[it.ref], marks[it.ref], it.ref in muted, saved[key(it.ref)]) }
        .groupBy { it.ref.relayUrl }
        .map { (url, chats) ->
            val info = pages[url]?.info
            // Sorts are stable: chats and relays nothing is known of keep the list's order.
            RelayChats(url, RelayPageStore.name(url, info), info?.iconUrl, chats.sortedByDescending { it.lastAt })
        }
        .sortedByDescending { it.chats.first().lastAt }

    private fun chat(entry: GroupList10009.Entry, state: GroupService.GroupState?, mark: Long?, muted: Boolean, saved: Saved?): RelayChat {
        val info = state?.info
        val id = entry.ref.groupId
        val loaded = state?.loaded == true
        val newest = state?.messages?.lastOrNull()?.createdAt ?: 0L
        return RelayChat(
            entry = entry,
            name = info?.name?.takeIf { it != id } ?: entry.name ?: saved?.name?.takeIf { info == null && it.isNotEmpty() } ?: id,
            pictureUrl = if (info != null) info.pictureUrl else saved?.picture,
            // Until its history is in, a chat never looks older or more read than it was left.
            lastAt = if (loaded) newest else maxOf(newest, saved?.lastAt ?: 0L),
            newCount = if (loaded) GroupUnread.newCount(state.messages, mark) else saved?.newCount ?: 0,
            muted = muted,
            live = GroupLive.count(state),
        )
    }

    fun toSave(relays: List<RelayChats>): Map<String, Saved> =
        relays.flatMap { it.chats }.associate { key(it.ref) to Saved(it.name, it.pictureUrl, it.lastAt, it.newCount) }
}

/**
 * The account's group relays with their chats, for the row on top of Messages,
 * a relay's list of chats and the Messages swipe-up. Sorted here, off the main
 * thread and once for all three, from what [GroupService] already holds: it
 * opens no connection. A small copy on this device (names, pictures, times and
 * counts, no messages) draws them at launch, before any relay answers.
 * Apple twin: the relay row's model (Tory).
 */
@Singleton
class GroupRelays internal constructor(
    private val groups: GroupService,
    marks: Flow<Map<GroupRef, Long>>,
    muted: Flow<Set<GroupRef>>,
    main: CoroutineDispatcher,
    private val work: CoroutineDispatcher,
    private val saveAfterMs: Long = 1_000,
) {
    @Inject constructor(groups: GroupService, unread: GroupUnread, mute: GroupMute) :
        this(groups, unread.marks, mute.muted, Dispatchers.Main.immediate, Dispatchers.Default)

    private data class Input(
        val account: String,
        val entries: List<GroupList10009.Entry>,
        val states: Map<GroupRef, GroupService.GroupState>,
        val marks: Map<GroupRef, Long>,
        val muted: Set<GroupRef>,
        val pages: Map<String, RelayPageStore.Entry>,
    )

    private val scope = CoroutineScope(SupervisorJob() + main)
    private val _relays = MutableStateFlow<List<RelayChats>>(emptyList())
    /** Newest activity first. */
    val relays: StateFlow<List<RelayChats>> = _relays.asStateFlow()

    private var savedFor: String? = null
    private var saved: Map<String, GroupRelayRows.Saved> = emptyMap()
    /** The newest rows and whose they are, waiting to be saved. */
    private val toSave = MutableStateFlow<Pair<String, List<RelayChats>>?>(null)

    init {
        scope.launch {
            combine(groups.entries, groups.states, marks, muted, groups.relayPages.entries) { entries, states, m, mu, pages ->
                Input(groups.account, entries, states, m, mu, pages)
            }.conflate().collect(::show)
        }
        scope.launch { save() }
    }

    private suspend fun show(now: Input) {
        if (now.account != savedFor) {
            saved = withContext(work) { load(groups.prefs, now.account) }
            savedFor = now.account
        }
        val kept = saved
        val next = withContext(work) { GroupRelayRows.build(now.entries, now.states, now.marks, now.muted, now.pages, kept) }
        // Another account by now: its own rows are on their way.
        if (now.account != groups.account) return
        _relays.value = next
        if (now.account.isNotEmpty()) toSave.value = now.account to next
    }

    /** At most once in [saveAfterMs], however busy the groups are. */
    private suspend fun save() {
        var last: List<RelayChats>? = null
        toSave.filterNotNull().collect {
            delay(saveAfterMs)
            val (account, relays) = toSave.value ?: return@collect
            if (relays === last) return@collect
            val copy = withContext(work) { GroupRelayRows.toSave(relays) }
            // Back on main, where an account is removed: a removed one is never written again.
            if (account != groups.account) return@collect
            last = relays
            if (account == savedFor) saved = copy
            groups.prefs.edit().putString(key(account), json.encodeToString(copy)).apply()
        }
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }
        private fun key(account: String) = "groups.rows.v1.$account"

        internal fun load(prefs: SharedPreferences, account: String): Map<String, GroupRelayRows.Saved> {
            if (account.isEmpty()) return emptyMap()
            val text = prefs.getString(key(account), null) ?: return emptyMap()
            return runCatching { json.decodeFromString<Map<String, GroupRelayRows.Saved>>(text) }.getOrDefault(emptyMap())
        }

        /** The account was removed from this device: its rows go with it. */
        internal fun forget(prefs: SharedPreferences, account: String) = prefs.edit().remove(key(account)).apply()
    }
}
