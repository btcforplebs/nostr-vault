package com.nostrvault.service.groups

import android.content.SharedPreferences
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.RelayPageAnswer
import com.nostrvault.data.model.groups.RelayPageInfo
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * What this device knows about group relays: each one's info page, for its
 * name and picture in the relay row of Messages, and the services its page found
 * ([RelayPageChecks]), good for a day. Nothing is asked here. Any thread.
 * Apple twin: Services/Groups/RelayPageStore.swift.
 */
class RelayPageStore internal constructor(private val prefs: SharedPreferences) {
    @Serializable
    data class Entry(
        val info: RelayPageInfo,
        /** Every service that answered yes, and when they were asked (ms). */
        val answer: RelayPageAnswer? = null,
        val checkedAt: Long? = null,
        /** When it was last read or shown, so the oldest goes first. */
        val usedAt: Long,
    )

    private val _entries = MutableStateFlow(
        prefs.getString(KEY, null)?.let { runCatching { json.decodeFromString<Map<String, Entry>>(it) }.getOrNull() }.orEmpty(),
    )
    val entries: StateFlow<Map<String, Entry>> = _entries.asStateFlow()

    fun info(relayUrl: String): RelayPageInfo? = _entries.value[relayUrl]?.info

    /** The services found within the last day. */
    fun answer(relayUrl: String, now: Long = System.currentTimeMillis()): RelayPageAnswer? {
        val entry = _entries.value[relayUrl] ?: return null
        val at = entry.checkedAt ?: return null
        return entry.answer.takeIf { now - at in 0 until KEPT_MS }
    }

    /** The relay's info page came in, from its group socket or its page. */
    @Synchronized
    fun remember(info: RelayPageInfo, relayUrl: String, now: Long = System.currentTimeMillis()) {
        val known = _entries.value[relayUrl]
        if (known != null && known.info == info && now - known.usedAt < KEPT_MS) return
        save(relayUrl, known?.copy(info = info, usedAt = now) ?: Entry(info, usedAt = now))
    }

    @Synchronized
    fun keep(answer: RelayPageAnswer, relayUrl: String, now: Long = System.currentTimeMillis()) {
        val known = _entries.value[relayUrl] ?: return
        save(relayUrl, known.copy(answer = answer, checkedAt = now, usedAt = now))
    }

    private fun save(relayUrl: String, entry: Entry) {
        val next = (_entries.value + (relayUrl to entry)).entries.sortedByDescending { it.value.usedAt }.take(CAP).associate { it.key to it.value }
        _entries.value = next
        prefs.edit().putString(KEY, json.encodeToString(next)).apply()
    }

    companion object {
        const val KEPT_MS = 24 * 60 * 60 * 1000L
        const val CAP = 40
        private const val KEY = "groups.relayPages.v1"
        private val json = Json { ignoreUnknownKeys = true }

        /** The relay's own name, or its host. */
        fun name(relayUrl: String, info: RelayPageInfo?): String = info?.name?.ifEmpty { null } ?: GroupRef(relayUrl, "").host
    }
}
