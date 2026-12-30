package com.nostrvault.service.groups

import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.GroupFrames
import com.nostrvault.data.model.groups.RelayGroupBook
import com.nostrvault.data.model.groups.RelayPageAnswer
import com.nostrvault.data.model.groups.RelayPageGroup
import com.nostrvault.data.model.groups.RelayPageInfo
import com.nostrvault.data.model.groups.RelayService
import com.nostrvault.data.model.groups.RelayServiceRules
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * Reads one relay for as long as its page (GroupRelayScreen) is open: the
 * groups it lists, the open ones' newest message, who is in voice, and who is
 * streaming. On a socket of its own that never signs in, so the relay isn't
 * told who is looking; your own groups come from [GroupService], which is
 * signed in where it has to be. [stop] ends all of it. Main thread only.
 * Apple twin: Services/Groups/RelayPageReader.swift.
 */
internal class RelayPageReader(
    private val relayUrl: String,
    private val scope: CoroutineScope,
    private val main: CoroutineDispatcher,
    private val parse: CoroutineDispatcher,
    private val store: RelayPageStore,
    private val connect: (String) -> RelayConnection,
    private val verify: (String) -> Boolean,
    private val checks: RelayPageChecks = RelayPageChecks(),
    private val allows: suspend (String) -> Boolean = RelayPageChecks::allows,
    /** Streams the Live feed already heard. */
    private val knownStreams: () -> List<LiveStream> = { emptyList() },
    private val blocked: () -> Set<String> = { emptySet() },
    /** A list comes in as a burst: it is drawn a few times a second, not once per event. */
    private val batchMs: Long = 200,
    /** Off: only the relay's groups are read, not what else it runs (its list of chats in Messages). */
    private val services: Boolean = true,
) {
    data class State(
        val groups: List<RelayPageGroup> = emptyList(),
        /** The relay's list is in (or the relay refused it, or gave up answering). */
        val listed: Boolean = false,
        /** On air now, checked one by one. */
        val live: List<LiveStream> = emptyList(),
        /** What it runs; null while that is being found out. */
        val answer: RelayPageAnswer? = null,
        /** Nobody answered at the relay's address. */
        val unreachable: Boolean = false,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var book = RelayGroupBook(relayUrl, null)
    private var socket: GroupSocket? = null
    private var job: Job? = null
    private var liveJob: Job? = null
    private var streams = emptyList<LiveStream>()
    private var liveAsked = false
    private var liveLoaded = false
    private var drops = 0

    fun start() {
        if (job != null) return
        job = scope.launch {
            if (!allows(relayUrl)) return@launch _state.update { it.copy(unreachable = true, listed = true) }
            if (!services) {
                val known = store.info(relayUrl) ?: checks.info(relayUrl).first?.also { store.remember(it, relayUrl) }
                if (known == null) return@launch _state.update { it.copy(unreachable = true, listed = true) }
                _state.update { it.copy(unreachable = false) }
                return@launch read(known)
            }
            val kept = store.answer(relayUrl)
            val info = store.info(relayUrl).takeIf { kept != null } ?: checks.info(relayUrl).first?.also { store.remember(it, relayUrl) }
            if (info == null) return@launch _state.update { it.copy(unreachable = true, listed = true) }
            _state.update { it.copy(unreachable = false) }
            read(info)
            if (kept != null) return@launch show(kept)
            val result = checks.run(relayUrl, info, onFound = ::show)
            if (result.complete) store.keep(result.answer, relayUrl)
            show(result.answer)
        }
    }

    fun stop() {
        job?.cancel()
        job = null
        liveJob?.cancel()
        liveJob = null
        socket?.close()
        socket = null
        liveAsked = false
        liveLoaded = false
        drops = 0
    }

    private fun read(info: RelayPageInfo) {
        book = RelayGroupBook(relayUrl, info.relayKey)
        val s = GroupSocket(relayUrl, scope, main, parse, connect, verify, batchMs)
        socket = s
        s.onFrames = { frames -> if (socket === s) handle(frames) }
        s.onState = { if (socket === s && it == WebSocketClient.ConnectionState.DISCONNECTED) dropped(s) }
        s.subscribe(LIST, RelayGroupBook.LIST_FILTERS)
        s.subscribe(VOICE, RelayGroupBook.VOICE_FILTERS)
        s.open()
    }

    /** The state before the first dial counts as one. After a few tries it gives up; the page says what it has. */
    private fun dropped(s: GroupSocket) {
        if (++drops <= MAX_DROPS) return
        s.close()
        _state.update { it.copy(listed = true) }
    }

    private fun show(found: RelayPageAnswer) {
        _state.update { it.copy(answer = found) }
        if (liveAsked || RelayService.STREAMING !in found.services) return
        liveAsked = true
        // What the Live feed already heard, and what the relay has.
        streams = knownStreams()
        checkLive()
        socket?.subscribe(LIVE, RelayServiceRules.LIVE_FILTERS)
    }

    private fun handle(frames: List<GroupSocket.Frame>) {
        var changed = false
        var streaming = false
        for (frame in frames) when (frame) {
            is GroupSocket.Frame.Event -> if (frame.subscription == LIVE) {
                if (frame.event.kind != LiveStream.KIND) continue
                val stream = LiveStream.from(frame.event.pubkey, frame.event.createdAt, frame.event.tags) ?: continue
                streams = streams + stream
                // After the stored ones: a stream that starts or ends while the page is open.
                if (liveLoaded) streaming = true
            } else {
                book.add(frame.event)
                changed = true
            }
            is GroupSocket.Frame.Eose -> { publish(); ended(frame.subscription) }
            is GroupSocket.Frame.Answer -> (frame.answer as? GroupFrames.Answer.Closed)?.let { publish(); ended(it.subscription) }
        }
        if (changed) publish()
        if (streaming) checkLive()
    }

    private fun ended(subscription: String) {
        if (subscription == LIVE) {
            liveLoaded = true
            return checkLive()
        }
        if (subscription != LIST) return
        _state.update { it.copy(listed = true) }
        RelayGroupBook.lastFilters(_state.value.groups).forEachIndexed { i, filters -> socket?.subscribe(LAST + i, filters) }
    }

    private fun publish() = _state.update { it.copy(groups = book.groups()) }

    /** An event saying "live" proves nothing: each address is asked. */
    private fun checkLive() {
        val candidates = RelayServiceRules.liveCandidates(streams, relayUrl, blocked()).take(10)
        liveJob?.cancel()
        liveJob = scope.launch {
            val playing = candidates.filter { checks.plays(it) }
            _state.update { it.copy(live = playing) }
        }
    }

    private companion object {
        const val LIST = "rp-list"
        const val VOICE = "rp-voice"
        const val LAST = "rp-last-"
        const val LIVE = "rp-live"
        const val MAX_DROPS = 4
    }
}
