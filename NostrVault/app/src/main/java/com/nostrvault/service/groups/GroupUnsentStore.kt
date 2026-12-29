package com.nostrvault.service.groups

import android.content.SharedPreferences
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/**
 * An account's group messages that no relay has taken yet, kept on this device so a restart or a switch of account
 * doesn't lose them. They come back as "Not sent": one that was still going may have arrived, and Try again sends the
 * same signed event, so it can't show twice.
 */
@Serializable
internal data class GroupUnsentStore(
    val id: String,
    val relay: String,
    val group: String,
    val text: String,
    val createdAt: Long,
    val frame: String,
    val extraTags: List<List<String>> = emptyList(),
    /** Why it wasn't sent; null while it was still going. */
    val reason: String? = null,
) {
    companion object {
        const val INTERRUPTED = "the group's relay hadn't answered yet"
        private const val MAX = 50
        private val json = Json { ignoreUnknownKeys = true }
        private val list = ListSerializer(serializer())
        private fun key(account: String) = "groups.unsent.v1.$account"

        fun save(prefs: SharedPreferences, account: String, outgoing: Collection<GroupService.Outgoing>) {
            if (account.isEmpty()) return
            val rows = outgoing.sortedBy { it.createdAt }.takeLast(MAX).map {
                GroupUnsentStore(
                    it.id, it.ref.relayUrl, it.ref.groupId, it.text, it.createdAt, it.frame, it.extraTags,
                    (it.state as? GroupSend.State.Failed)?.reason,
                )
            }
            prefs.edit().apply { if (rows.isEmpty()) remove(key(account)) else putString(key(account), json.encodeToString(list, rows)) }.apply()
        }

        /** The account was removed from this device: its messages go with it. */
        fun forget(prefs: SharedPreferences, account: String) = prefs.edit().remove(key(account)).apply()

        fun load(prefs: SharedPreferences, account: String, allowLoopback: Boolean): Map<String, GroupService.Outgoing> {
            if (account.isEmpty()) return emptyMap()
            val text = prefs.getString(key(account), null) ?: return emptyMap()
            return runCatching { json.decodeFromString(list, text) }.getOrDefault(emptyList()).mapNotNull { row ->
                val ref = GroupRef.make(row.relay, row.group, allowLoopback).refOrNull() ?: return@mapNotNull null
                row.id to GroupService.Outgoing(
                    row.id, ref, row.text, row.createdAt, row.frame, GroupSend.State.Failed(row.reason ?: INTERRUPTED), row.extraTags,
                )
            }.toMap()
        }
    }
}
