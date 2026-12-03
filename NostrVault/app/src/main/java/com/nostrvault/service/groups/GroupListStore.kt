package com.nostrvault.service.groups

import android.content.SharedPreferences
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * This device's copy of an account's group rows, so they show at launch before
 * the network answers, plus the joins and leaves made here that the published
 * kind 10009 doesn't have yet. Per account, in SharedPreferences (a few short
 * tags; no messages are stored). Apple twin: Services/Groups/GroupListStore.swift.
 */
@Serializable
data class GroupListStore(
    /** The rows last shown, as 10009 `group` tags. */
    val shownTags: List<List<String>> = emptyList(),
    /** The last published list read (its `group` entries, as tags). */
    val remoteTags: List<List<String>> = emptyList(),
    /** Joined here; shown until the published list has them. */
    val joinTags: List<List<String>> = emptyList(),
    /** Left here (relay, id); hidden until the published list drops them. */
    val leaveTags: List<List<String>> = emptyList(),
    /** A published list has been read for this account at least once. */
    val remoteRead: Boolean = false,
) {
    fun remote(allowLoopback: Boolean) = GroupList10009.entries(remoteTags, allowLoopback)
    fun joins(allowLoopback: Boolean) = GroupList10009.entries(joinTags, allowLoopback)
    fun leaves(allowLoopback: Boolean): Set<GroupRef> =
        leaveTags.mapNotNull { if (it.size == 2) GroupRef.make(it[0], it[1], allowLoopback).refOrNull() else null }.toSet()

    /** The published list was read: a join it has, or a leave it dropped, is done. */
    fun withRemote(entries: List<GroupList10009.Entry>, allowLoopback: Boolean): GroupListStore {
        val have = entries.map { it.ref }.toSet()
        return copy(
            remoteTags = GroupList10009.tags(entries),
            remoteRead = true,
            joinTags = GroupList10009.tags(joins(allowLoopback).filter { it.ref !in have }),
            leaveTags = leaves(allowLoopback).filter { it in have }.map(::leaveTag),
        )
    }

    /**
     * What to show: the published list (or, before one was ever read, the rows
     * last shown) with this device's joins and leaves on top.
     */
    fun shown(allowLoopback: Boolean): List<GroupList10009.Entry> {
        val base = if (remoteRead) remote(allowLoopback) else GroupList10009.entries(shownTags, allowLoopback)
        return GroupList10009.merged(base, joins(allowLoopback), leaves(allowLoopback))
    }

    fun joined(entry: GroupList10009.Entry, allowLoopback: Boolean): GroupListStore {
        val joins = joins(allowLoopback)
        return copy(
            leaveTags = leaves(allowLoopback).filter { it != entry.ref }.map(::leaveTag),
            joinTags = if (joins.any { it.ref == entry.ref }) joinTags else joinTags + GroupList10009.tags(listOf(entry)),
        )
    }

    fun left(ref: GroupRef, allowLoopback: Boolean): GroupListStore {
        val leaves = leaves(allowLoopback)
        return copy(
            joinTags = GroupList10009.tags(joins(allowLoopback).filter { it.ref != ref }),
            leaveTags = if (ref in leaves) leaveTags else leaveTags + listOf(leaveTag(ref)),
        )
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }
        private fun leaveTag(ref: GroupRef) = listOf(ref.relayUrl, ref.groupId)
        private fun key(account: String) = "groups.list.v1.$account"

        fun load(prefs: SharedPreferences, account: String): GroupListStore {
            if (account.isEmpty()) return GroupListStore()
            val text = prefs.getString(key(account), null) ?: return GroupListStore()
            return runCatching { json.decodeFromString(serializer(), text) }.getOrDefault(GroupListStore())
        }

        fun save(prefs: SharedPreferences, account: String, store: GroupListStore) {
            if (account.isEmpty()) return
            prefs.edit().putString(key(account), json.encodeToString(serializer(), store)).apply()
        }
    }
}
