package com.nostrvault.service.groups

import android.content.Context
import com.nostrvault.data.model.groups.GroupRef
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton

/**
 * One group's notification setting (Logen go, RESEARCH/NV_GROUP_MUTE_CHECK_2026_12_07 §3):
 * On, Mentions only, or muted (for 1 h, 8 h, or until turned back on).
 * [until] is the epoch second a timed mute lapses; null means it never does.
 */
data class GroupMuteSetting(val mode: Mode, val until: Long? = null) {
    enum class Mode { ON, MENTIONS, MUTED }

    companion object {
        val ON = GroupMuteSetting(Mode.ON)
    }
}

/** What the mute settings decide. Pure, so it is unit tested. */
object GroupMuteRule {
    const val HOUR = 3_600L

    /** The choices, in menu order: label to the setting picked at [now]. */
    fun choices(now: Long): List<Pair<String, GroupMuteSetting>> = listOf(
        "On" to GroupMuteSetting.ON,
        "Mentions only" to GroupMuteSetting(GroupMuteSetting.Mode.MENTIONS),
        "Mute for 1 hour" to GroupMuteSetting(GroupMuteSetting.Mode.MUTED, now + HOUR),
        "Mute for 8 hours" to GroupMuteSetting(GroupMuteSetting.Mode.MUTED, now + 8 * HOUR),
        "Mute until I turn it back on" to GroupMuteSetting(GroupMuteSetting.Mode.MUTED),
    )

    /**
     * Whether [choices]' row [index] is the setting in force: a timed mute
     * checks 1 hour while at most an hour is left, else 8 hours.
     */
    fun isChoice(index: Int, setting: GroupMuteSetting?, now: Long): Boolean {
        val s = effective(setting, now)
        return index == when (s.mode) {
            GroupMuteSetting.Mode.ON -> 0
            GroupMuteSetting.Mode.MENTIONS -> 1
            GroupMuteSetting.Mode.MUTED -> when (val until = s.until) {
                null -> 4
                else -> if (until - now <= HOUR) 2 else 3
            }
        }
    }

    /** [setting] as it stands at [now]: a lapsed timed mute is On again. */
    fun effective(setting: GroupMuteSetting?, now: Long): GroupMuteSetting {
        if (setting == null) return GroupMuteSetting.ON
        val until = setting.until
        return if (until != null && now >= until) GroupMuteSetting.ON else setting
    }

    /** Muted right now: no alert, no pill, out of the Messages dot; the row shows a grey dot. */
    fun isMuted(setting: GroupMuteSetting?, now: Long): Boolean =
        effective(setting, now).mode == GroupMuteSetting.Mode.MUTED

    /** Whether a new message may ring: muted never, Mentions only when it names you. */
    fun allowsAlert(setting: GroupMuteSetting?, now: Long, mentionsMe: Boolean): Boolean =
        when (effective(setting, now).mode) {
            GroupMuteSetting.Mode.ON -> true
            GroupMuteSetting.Mode.MENTIONS -> mentionsMe
            GroupMuteSetting.Mode.MUTED -> false
        }

    /** The groups muted at [now]. */
    fun mutedNow(settings: Map<GroupRef, GroupMuteSetting>, now: Long): Set<GroupRef> =
        settings.filterValues { isMuted(it, now) }.keys

    /** The next epoch second a timed mute lapses, or null when none will. */
    fun nextLapse(settings: Map<GroupRef, GroupMuteSetting>, now: Long): Long? =
        settings.values.mapNotNull { it.until }.filter { it > now }.minOrNull()

    /** The row's and Group info's short label. */
    fun label(setting: GroupMuteSetting?, now: Long): String {
        val s = effective(setting, now)
        return when (s.mode) {
            GroupMuteSetting.Mode.ON -> "On"
            GroupMuteSetting.Mode.MENTIONS -> "Mentions only"
            GroupMuteSetting.Mode.MUTED -> if (s.until == null) "Muted" else "Muted for ${left(s.until - now)}"
        }
    }

    private fun left(seconds: Long): String {
        val minutes = (seconds + 59) / 60
        return if (minutes < 60) "$minutes min" else "${(minutes + 59) / 60} h"
    }

    /** Stored form: "MUTED:1796642460", "MUTED:", "MENTIONS:"; null when unreadable. */
    fun encode(setting: GroupMuteSetting): String = setting.mode.name + ":" + (setting.until?.toString() ?: "")

    fun decode(raw: String?): GroupMuteSetting? {
        val at = raw?.indexOf(':') ?: return null
        if (at < 0) return null
        val mode = GroupMuteSetting.Mode.entries.firstOrNull { it.name == raw.substring(0, at) } ?: return null
        val rest = raw.substring(at + 1)
        val until = if (rest.isEmpty()) null else rest.toLongOrNull() ?: return null
        return GroupMuteSetting(mode, until)
    }
}

/**
 * Each group's notification setting for the active account, on this device
 * only (the read marks' prefs file, MessagesTabPrefs). Nothing is signed or
 * published. [muted] is the set muted right now; it changes when a setting
 * does and again when a timed mute lapses, so the Messages dot comes back on
 * its own. Apple twin: GroupMuteStore (Tal).
 */
@Singleton
class GroupMute internal constructor(
    private val groups: GroupService,
    private val load: (account: String) -> Map<GroupRef, GroupMuteSetting>,
    private val save: (account: String, ref: GroupRef, setting: GroupMuteSetting) -> Unit,
    private val now: () -> Long,
    main: CoroutineDispatcher,
) {
    @Inject constructor(@ApplicationContext context: Context, groups: GroupService) :
        this(groups, Store(context), Dispatchers.Main.immediate) {
        // The lapse timer's delay stops in deep sleep: back in the foreground, a timed mute that ran out meanwhile ends now.
        scope.launch {
            androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
                override fun onStart(owner: androidx.lifecycle.LifecycleOwner) = refresh()
            })
        }
    }

    private constructor(groups: GroupService, store: Store, main: CoroutineDispatcher) :
        this(groups, store::load, store::save, { System.currentTimeMillis() / 1000 }, main)

    private val scope = CoroutineScope(SupervisorJob() + main)
    private var account: String? = null
    private var lapse: Job? = null

    private val _settings = MutableStateFlow<Map<GroupRef, GroupMuteSetting>>(emptyMap())
    /** Every stored setting of the active account, lapsed ones included (see [GroupMuteRule.effective]). */
    val settings: StateFlow<Map<GroupRef, GroupMuteSetting>> = _settings.asStateFlow()

    private val _muted = MutableStateFlow<Set<GroupRef>>(emptySet())
    /** Groups muted right now. */
    val muted: StateFlow<Set<GroupRef>> = _muted.asStateFlow()

    init {
        scope.launch { groups.entries.collect { reloadIfSwitched() } }
    }

    /** [ref]'s setting right now. */
    fun setting(ref: GroupRef): GroupMuteSetting = GroupMuteRule.effective(current()[ref], now())

    /** Whether a message in [ref] may ring now. */
    fun allowsAlert(ref: GroupRef, mentionsMe: Boolean): Boolean =
        GroupMuteRule.allowsAlert(current()[ref], now(), mentionsMe)

    fun set(ref: GroupRef, setting: GroupMuteSetting) {
        reloadIfSwitched()
        val acct = account?.takeIf { it.isNotEmpty() } ?: return
        save(acct, ref, setting)
        _settings.value = if (setting.mode == GroupMuteSetting.Mode.ON) _settings.value - ref else _settings.value + (ref to setting)
        publish()
    }

    /** Judges the settings against the clock again (a timed mute may have run out while the phone slept). */
    fun refresh() { reloadIfSwitched(); publish() }

    private fun current(): Map<GroupRef, GroupMuteSetting> { reloadIfSwitched(); return _settings.value }

    private fun reloadIfSwitched() {
        val acct = groups.account
        if (acct == account) return
        account = acct
        _settings.value = if (acct.isEmpty()) emptyMap() else load(acct)
        publish()
    }

    private fun publish() {
        val at = now()
        val next = GroupMuteRule.mutedNow(_settings.value, at)
        if (next != _muted.value) _muted.value = next
        lapse?.cancel()
        val wake = GroupMuteRule.nextLapse(_settings.value, at) ?: return
        lapse = scope.launch {
            delay((wake - at) * 1000)
            publish()
        }
    }

    /** The stored settings: one prefs key per account and group, beside the read marks. */
    private class Store(context: Context) {
        private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun load(account: String): Map<GroupRef, GroupMuteSetting> {
            val prefix = "$KEY_PREFIX$account:"
            return prefs.all.mapNotNull { (key, value) ->
                if (!key.startsWith(prefix)) return@mapNotNull null
                val ref = refOf(key.removePrefix(prefix)) ?: return@mapNotNull null
                val setting = GroupMuteRule.decode(value as? String) ?: return@mapNotNull null
                ref to setting
            }.toMap()
        }

        fun save(account: String, ref: GroupRef, setting: GroupMuteSetting) {
            val key = key(account, ref)
            if (setting.mode == GroupMuteSetting.Mode.ON) prefs.edit().remove(key).apply()
            else prefs.edit().putString(key, GroupMuteRule.encode(setting)).apply()
        }
    }

    companion object {
        /** The read marks' file (MessagesTabPrefs). */
        private const val PREFS = "nv_messages_tabs"
        private const val KEY_PREFIX = "mute:"
        internal fun key(account: String, ref: GroupRef) = "$KEY_PREFIX$account:${ref.relayUrl}|${ref.groupId}"

        /** "wss://relay|groupid" back to its group (the relay URL may hold no '|'; the id is last). */
        internal fun refOf(tail: String): GroupRef? {
            val at = tail.lastIndexOf('|')
            if (at <= 0 || at == tail.length - 1) return null
            return GroupRef(tail.substring(0, at), tail.substring(at + 1))
        }
    }
}
