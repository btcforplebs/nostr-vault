package com.nostrvault.service.groups

import com.nostrvault.data.model.ChatOlder
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.GroupHistory
import com.nostrvault.data.model.groups.GroupRef
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * A group's messages from before the newest few hundred that its open REQ
 * brings, a page at a time as the reader scrolls up, and the ones missed while
 * the connection was down, by itself ([GroupHistory]). Only the relay's own
 * empty answer means there is nothing older; silence or a refusal can be asked
 * again. Runs on the service's main thread, like the rest of it.
 */
class GroupOlder internal constructor(private val service: GroupService) {
    private class Walk {
        val history = GroupHistory()
        var sub: String? = null
        /** Its messages the chat didn't have. */
        val fresh = ArrayList<String>()
        var timer: Job? = null
    }

    private val walks = HashMap<GroupRef, Walk>()
    private val _states = MutableStateFlow<Map<GroupRef, ChatOlder>>(emptyMap())
    val states: StateFlow<Map<GroupRef, ChatOlder>> = _states.asStateFlow()

    /** The reader is near the oldest message here. */
    fun load(ref: GroupRef) {
        service.scope.launch { if ((_states.value[ref] ?: ChatOlder.MAYBE) == ChatOlder.MAYBE) ask(ref) }
    }

    fun retry(ref: GroupRef) {
        service.scope.launch { if (_states.value[ref] == ChatOlder.UNANSWERED) ask(ref) }
    }

    private fun ask(ref: GroupRef) {
        val state = service.states.value[ref] ?: return
        // The newest page comes first; its own problems have their own line.
        if (!state.loaded) return
        val oldest = state.messages.firstOrNull()?.createdAt ?: return
        val socket = service.sockets[ref.relayUrl] ?: return
        val walk = walks.getOrPut(ref) { Walk() }
        if (walk.sub != null) return
        val id = service.subId("go")
        walk.sub = id
        walk.fresh.clear()
        val until = walk.history.ask(oldest)
        service.subscriptions[id] = GroupService.Sub(ref, GroupService.SubRole.OLDER)
        socket.subscribe(id, listOf(GroupFrames.contentFilter(ref, PAGE, until = until)))
        socket.open()
        set(ref, ChatOlder.LOADING)
        walk.timer?.cancel()
        walk.timer = service.scope.launch {
            delay(ANSWER_MS)
            stop(ref, id, ChatOlder.UNANSWERED)
        }
    }

    /** Message [id] of [ref]'s page; [isNew] when the chat didn't have it. */
    internal fun got(ref: GroupRef, id: String, createdAt: Long, isNew: Boolean) {
        val walk = walks[ref] ?: return
        walk.history.arrived(id, createdAt)
        if (isNew) walk.fresh += id
    }

    /** A message of the group's open REQ: its first answer says where the older ones begin. */
    internal fun live(ref: GroupRef, id: String, createdAt: Long) =
        walks.getOrPut(ref) { Walk() }.history.liveArrived(id, createdAt, System.currentTimeMillis() / 1000)

    /** The open REQ's stored messages are all in; what the line missed is read now. */
    internal fun liveEnded(ref: GroupRef) {
        val walk = walks.getOrPut(ref) { Walk() }
        // The line is back: what it cut off can be asked for again.
        if (_states.value[ref] == ChatOlder.UNANSWERED) set(ref, ChatOlder.MAYBE)
        if (walk.history.liveEnded()) ask(ref)
    }

    /** The relay's connection dropped: no answer to a page on its way will come. */
    internal fun lineDropped(relayUrl: String) {
        for ((ref, walk) in walks.toMap()) {
            if (ref.relayUrl != relayUrl) continue
            walk.sub?.let { stop(ref, it, ChatOlder.UNANSWERED) }
            walk.history.lineDropped()
        }
    }

    internal fun ended(sub: GroupService.Sub, id: String) {
        val ref = sub.ref
        if (sub.role == GroupService.SubRole.OLDER_REACTIONS) return close(ref, id)
        val walk = walks[ref]?.takeIf { it.sub == id } ?: return
        val next = walk.history.ended()
        val fresh = walk.fresh.toList()
        stop(ref, id, if (next == GroupHistory.Next.NOTHING_OLDER) ChatOlder.NONE else ChatOlder.MAYBE)
        reactionsFor(ref, fresh)
        // A gap is filled without waiting for the reader; so is a page that held only what was here already.
        if (next == GroupHistory.Next.ASK_NOW || (next == GroupHistory.Next.MAY_HAVE_OLDER && fresh.isEmpty())) ask(ref)
    }

    internal fun refused(sub: GroupService.Sub, id: String) =
        if (sub.role == GroupService.SubRole.OLDER_REACTIONS) close(sub.ref, id) else stop(sub.ref, id, ChatOlder.UNANSWERED)

    private fun stop(ref: GroupRef, id: String, next: ChatOlder) {
        val walk = walks[ref]?.takeIf { it.sub == id } ?: return
        walk.timer?.cancel()
        walk.sub = null
        walk.history.gaveUp() // nothing to do after an EOSE
        close(ref, id)
        set(ref, next)
    }

    private fun close(ref: GroupRef, id: String) {
        service.sockets[ref.relayUrl]?.unsubscribe(id)
        service.subscriptions.remove(id)
    }

    /** The reactions to a page's messages: the open REQ only brings the group's newest ones. */
    private fun reactionsFor(ref: GroupRef, ids: List<String>) {
        if (ids.isEmpty()) return
        val socket = service.sockets[ref.relayUrl] ?: return
        val id = service.subId("gor")
        service.subscriptions[id] = GroupService.Sub(ref, GroupService.SubRole.OLDER_REACTIONS)
        socket.subscribe(id, listOf(GroupFrames.reactionsTo(ref, ids)))
    }

    internal fun forget(ref: GroupRef) {
        walks.remove(ref)?.timer?.cancel()
        _states.value = _states.value - ref
    }

    internal fun clear() {
        walks.values.forEach { it.timer?.cancel() }
        walks.clear()
        _states.value = emptyMap()
    }

    private fun set(ref: GroupRef, next: ChatOlder) { _states.value = _states.value + (ref to next) }

    private companion object {
        const val PAGE = 100
        const val ANSWER_MS = 12_000L
    }
}
