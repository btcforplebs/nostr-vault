package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupInfo
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/**
 * Join requests a closed group's relay took but no admin has approved yet
 * (one-tap Join part 1; Logen 12-04: a waiting request stays listed as
 * "Requested"). Kept on this device only, per account, never in the 10009:
 * a request isn't membership.
 *
 * Each one watches its relay for the 9000 (or a 39002) that adds us, from a
 * little before the request, so an approval while the app was closed is found
 * too. Only a relay that named its key (NIP-11) can confirm one, so a request
 * is kept only for such a relay (GroupSending.joinNow); on a relay that refuses
 * a code-less 9021 (pyramid) the relay's reason is shown instead.
 *
 * Runs on [GroupService.main]. Web twin: net/groups.js "Requests waiting for an admin".
 */
class GroupRequests internal constructor(private val g: GroupService) {
    @Serializable
    data class Request(val relay: String, val id: String, val name: String? = null, val at: Long) {
        fun ref(allowLoopback: Boolean): GroupRef? = GroupRef.make(relay, id, allowLoopback).refOrNull()
    }

    private val _list = MutableStateFlow<List<Request>>(emptyList())
    val list: StateFlow<List<Request>> = _list.asStateFlow()

    internal fun refs(): Set<GroupRef> = _list.value.mapNotNull { it.ref(g.allowLoopback) }.toSet()

    fun isRequested(ref: GroupRef): Boolean = ref in refs()

    /** The account changed: read its requests and watch each again. */
    internal fun load() {
        val text = if (g.account.isEmpty()) null else g.prefs.getString(key(g.account), null)
        _list.value = text?.let { runCatching { json.decodeFromString(serializer, it) }.getOrNull() }
            .orEmpty().filter { it.ref(g.allowLoopback) != null }
        _list.value.forEach(::watch)
        g.updateRelayKeys()
    }

    internal fun add(ref: GroupRef, name: String?, at: Long) {
        val r = Request(ref.relayUrl, ref.groupId, name, at)
        _list.value = _list.value.filter { it.ref(g.allowLoopback) != ref } + r
        save()
        g.updateRelayKeys()
        watch(r)
    }

    /** Takes [ref]'s request off this device (approved, cancelled, or removed by hand). */
    internal fun drop(ref: GroupRef) {
        if (_list.value.none { it.ref(g.allowLoopback) == ref }) return
        _list.value = _list.value.filter { it.ref(g.allowLoopback) != ref }
        save()
        for ((id, sub) in g.subscriptions.toMap()) {
            if (sub.ref != ref || sub.role != GroupService.SubRole.REQUEST_WATCH) continue
            g.sockets[ref.relayUrl]?.unsubscribe(id)
            g.subscriptions.remove(id)
        }
        g.updateRelayKeys()
    }

    /** Removes a request here without asking the relay (Cancel failed and the user gave up). */
    fun forget(ref: GroupRef) {
        drop(ref)
        g.apply(g.entries.value)
    }

    /** A relay-signed 9000 naming us, or a 39002 listing us: a request waiting on it becomes the group. */
    internal fun confirm(event: GroupWireEvent, ref: GroupRef) {
        if (!GroupFrames.confirmsMember(event, ref, g.account)) return
        val r = _list.value.firstOrNull { it.ref(g.allowLoopback) == ref } ?: return
        // A join of ours deciding it right now saves the row itself.
        if (g.pendingJoins.values.any { it.ref == ref }) return
        drop(ref)
        var store = g.store()
        store = store.joined(GroupList10009.Entry(ref, g.states.value[ref]?.info?.name ?: r.name?.let { GroupInfo.cleanName(it).ifEmpty { null } }), g.allowLoopback)
        g.save(store)
        g.reopen(ref)
        g.listChanged()
        g.apply(store.shown(g.allowLoopback))
    }

    private fun watch(r: Request) {
        val ref = r.ref(g.allowLoopback) ?: return
        g.watch(ref, content = false)
        if (g.subscriptions.values.any { it.ref == ref && it.role == GroupService.SubRole.REQUEST_WATCH }) return
        val id = g.subId("gr")
        g.subscriptions[id] = GroupService.Sub(ref, GroupService.SubRole.REQUEST_WATCH)
        g.socket(ref.relayUrl).subscribe(id, listOf(GroupFrames.membershipFilter(ref, g.account, r.at - 30)))
    }

    private fun save() {
        if (g.account.isEmpty()) return
        g.prefs.edit().putString(key(g.account), json.encodeToString(serializer, _list.value)).apply()
    }

    private companion object {
        val json = Json { ignoreUnknownKeys = true }
        val serializer = ListSerializer(Request.serializer())
        fun key(account: String) = "groups.requests.v1.$account"
    }
}
