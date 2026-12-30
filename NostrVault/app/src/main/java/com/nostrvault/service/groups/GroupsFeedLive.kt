package com.nostrvault.service.groups

import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.RelayServiceRules
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Who is live from the relay the Groups feed is on. The announcements come in
 * on the feed's own connection ([GroupsFeedReader]); one saying "live" proves
 * nothing, so each stream's address is asked before it shows. On [queue] only.
 * Apple twin: GroupsFeedLive.swift.
 */
internal class GroupsFeedLive(
    private val scope: CoroutineScope,
    private val queue: CoroutineDispatcher,
    private val plays: suspend (LiveStream) -> Boolean,
    private val allows: suspend (String) -> Boolean,
    private val blocked: () -> Set<String>,
) {
    /** On air now at [relay], checked one by one. */
    data class State(val relay: String = "", val live: List<LiveStream> = emptyList())

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var relay = ""
    private var streams = emptyList<LiveStream>()
    private var listed = false
    private var check: Job? = null

    /** The feed moved to [relay]. */
    fun follow(relay: String) {
        if (relay == this.relay) return
        this.relay = relay
        check?.cancel()
        streams = emptyList()
        listed = false
        _state.value = State(relay)
    }

    fun heard(relay: String, stream: LiveStream) {
        follow(relay)
        val known = streams.firstOrNull { it.address == stream.address }
        if (known != null && known.createdAt >= stream.createdAt) return
        streams = streams.filter { it.address != stream.address } + stream
        // After the stored ones: a stream that starts or ends while you look.
        if (listed) recheck()
    }

    fun listed(relay: String) {
        follow(relay)
        listed = true
        recheck()
    }

    fun recheck() {
        if (!listed) return
        val at = relay
        val candidates = RelayServiceRules.liveCandidates(streams, at, blocked()).take(10)
        check?.cancel()
        check = scope.launch(queue) {
            val playing = if (candidates.isNotEmpty() && allows(at)) candidates.filter { plays(it) } else emptyList()
            _state.value = State(at, playing)
        }
    }
}
