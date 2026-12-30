package com.nostrvault.ui.screens.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.AccountRelayLists
import com.nostrvault.relay.RelayLastSave
import com.nostrvault.relay.RelayLastSave.ListKind
import com.nostrvault.relay.relayListsFor
import com.nostrvault.relay.HavenConfig
import com.nostrvault.relay.PublicRelayList
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayListRepair
import com.nostrvault.relay.isOwnerAccount
import com.nostrvault.relay.relayView
import com.nostrvault.service.RelayListPublish
import com.nostrvault.service.cachedRelayListsImpl
import com.nostrvault.service.lookupRelayListsImpl
import com.nostrvault.service.publishOwnerRelayListTagsImpl
import com.nostrvault.service.usePublishedRelayLists
import com.nostrvault.service.publishFirstDMRelayList
import com.nostrvault.service.publishFirstRelayList
import com.nostrvault.relay.RelayListsUnknownNote
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelaySaveTrail
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.publishDMRelayList
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as CoroutineJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import javax.inject.Inject

/** How a relay answered the probe from this device. */
sealed class RelayProbeResult {
    data object Probing : RelayProbeResult()
    data class Answered(val milliseconds: Int) : RelayProbeResult()
    /** Didn't connect or answer; why, in plain words ([RelayFailReason]). */
    data class Unreachable(val why: String) : RelayProbeResult()

    companion object {
        /** Slower than this shows as "slow". */
        const val SLOW_MS = 500
    }
}

/**
 * Settings > Relays: every relay the owner uses on one screen, as a draft
 * (Logen 2026-10-31, option A; see [RelayDraft]). Dots, Remove and Add only
 * change the draft. Save writes it to the config and, after a confirm
 * sheet, publishes kind 10002 / 10050 from the Yours rows; App defaults,
 * Search and Import stay on this device. The Recommended page suggests
 * relays the follows write to and the fastest well-known relays; Never
 * connect blocks a relay and publishes kind 10006.
 */
@HiltViewModel
class RelayMatrixViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val feedService: FeedService,
) : ViewModel() {

    val config = configStore.config

    /**
     * The account this page is for: the one active when it opened (#3939). Its own lists are shown, looked up,
     * saved and published, signed by its own key; before, every account saw and edited the owner's.
     */
    private val accountNpub: String = configStore.config.value.activeOrOwnerNpub()
    private val accountHex: String = nostrService.activeHexPubkey
    private val isOwner: Boolean = configStore.config.value.isOwnerAccount(accountNpub)

    /** [cfg] with this page's account's lists in the relay fields ([relayView]). */
    private fun view(cfg: HavenConfig): HavenConfig = cfg.relayView(accountNpub)

    private val _repairOffered = MutableStateFlow(false)
    /** The device's copy is held or stamped after the published lists and differs: "Use your published lists" ([RelayListRepair]). */
    val repairOffered = _repairOffered.asStateFlow()
    private var lastPublished: RelayDraft.Published? = null

    // Speeds from an earlier visit show at once; only relays without one are probed (RelayProbeCache).
    private val _results = MutableStateFlow(RelayProbeCache.fresh())
    val results = _results.asStateFlow()

    /**
     * Opens on the lists this phone already has; the looked-up lists replace
     * them when every relay has answered or timed out ([checking]).
     */
    private val _draft = MutableStateFlow<RelayDraft.State?>(null)
    val draft = _draft.asStateFlow()

    private val _checking = MutableStateFlow(true)
    /** The published lists are still being looked up; Save waits for them. */
    val checking = _checking.asStateFlow()

    /** Edits since the screen opened or last saved, replayed onto the looked-up lists (at open and at Check again). */
    private val editLog = mutableListOf<(RelayDraft.State) -> RelayDraft.State>()

    private val _saveReport = MutableStateFlow<List<String>>(emptyList())
    /** The last Save, one line per list it touched: published, held here, or not saved and why (Tron #3508 1). */
    val saveReport = _saveReport.asStateFlow()

    private val _notPublished = MutableStateFlow<List<Pair<String, String>>>(emptyList())
    /** Lists the last Save kept on this device, each with why it wasn't published ([com.nostrvault.service.RelayListPublish]). */
    val notPublished = _notPublished.asStateFlow()

    private val _blockedThisVisit = MutableStateFlow(false)
    /** Never Connect changed on this visit: it is saved and published at once, not at Save (D6). */
    val blockedThisVisit = _blockedThisVisit.asStateFlow()

    /** This account's last Save, whichever screen made it: a list still with the signer is refused ([RelaySaveTrail]). */
    private val lastSave = RelayLastSave.shared

    private var blockedJob: CoroutineJob? = null
    private var blockedPending = false

    data class FollowInfo(
        val suggestions: List<RelayMatrix.FollowSuggestion> = emptyList(),
        val withLists: Int = 0,
        val follows: Int = 0,
    )

    private val _follow = MutableStateFlow(FollowInfo())
    val follow = _follow.asStateFlow()

    init {
        // Rows and speed dots at once, from what this phone has: the lookup
        // waits on its slowest relay, up to 6 s (sweep 11-01).
        val opening = configStore.config.value.let { cfg ->
            RelayDraft.start(RelayMatrix.lists(view(cfg)), nostrService.cachedRelayListsImpl(accountHex), pinned(cfg), RelayDraft.stamps(view(cfg)))
        }
        _draft.value = opening
        probe(RelayMatrix.needingProbe(opening.layout.map { it.url }, _results.value.keys))
        lookUp()
    }

    /** Looks the published lists up and lays the edits made so far over them. */
    private fun lookUp() {
        _checking.value = true
        viewModelScope.launch {
            val published = publishedNow()
            val cfg = configStore.config.value
            lastPublished = published
            _repairOffered.value = RelayListRepair.offered(view(cfg), published)
            val looked = RelayDraft.start(RelayMatrix.lists(view(cfg)), published, pinned(cfg), RelayDraft.stamps(view(cfg)))
            val state = RelayDraft.replay(looked, editLog.toList())
            _draft.value = state
            _checking.value = false
            probe(RelayMatrix.needingProbe(state.layout.map { it.url }, _results.value.keys))
            refreshSuggestions()
        }
    }

    /**
     * The published lists, with the last Save in them: relays can lag a few seconds behind it, so they are asked
     * again. Still without it, or with that Save still at the signer, they count as not known, or a Save from this
     * page would undo it.
     */
    private suspend fun publishedNow(): RelayDraft.Published {
        var published = lookedUp()
        repeat(RelayLastSave.LOOK_AGAIN) {
            if (!lastSave.isBehind(accountNpub, published)) return@repeat
            delay(RelayLastSave.LOOK_AGAIN_AFTER_MS)
            published = lookedUp()
        }
        val unsettled = lastSave.isBehind(accountNpub, published) || ListKind.entries.any { lastSave.isWaiting(accountNpub, it) }
        return if (unsettled) RelayLastSave.unsettled(published) else published
    }

    private suspend fun lookedUp(): RelayDraft.Published = RelayListsUnknownNote.publishedOrCached(
        { nostrService.lookupRelayListsImpl(accountHex) }, { nostrService.cachedRelayListsImpl(accountHex) },
    )

    /**
     * The health line's Check again: time [urls] again, and look the lists up again when the last lookup didn't
     * settle them. Edits made so far are kept.
     */
    fun checkAgain(urls: List<String>) {
        urls.forEach(::recheck)
        val state = _draft.value
        if (!_checking.value && state != null && RelaysPageModel.unchecked(state)) lookUp()
    }

    /** The lists the screen shows: the draft once loaded, else the config. */
    private fun currentLists(): RelayMatrix.Lists =
        _draft.value?.draft ?: RelayMatrix.lists(view(configStore.config.value))

    /** Walks every follow's relay list, so it runs when asked, not per frame. */
    fun refreshSuggestions() {
        val cfg = configStore.config.value
        val follows = feedService.followedPubkeys.value
        val outbox = nostrService.outboxRelays.value
        _follow.value = FollowInfo(
            suggestions = RelayMatrix.followSuggestions(
                follows, outbox, currentLists(), cfg.blockedRelays, pinned(cfg)),
            withLists = RelayMatrix.followsWithRelayLists(follows, outbox),
            follows = follows.size,
        )
    }

    /** Never connect: blocked now (kind 10006), out of the lists on Save. */
    fun block(url: String) {
        val cfg = configStore.config.value
        setBlocked(RelayMatrix.blocking(url, currentLists(), cfg.blockedRelays).second)
        edit { RelayDraft.remove(it, RelayMatrix.key(url)) }
    }

    fun unblock(url: String) = setBlocked(RelayMatrix.unblocking(url, configStore.config.value.blockedRelays))

    private fun setBlocked(blocked: List<String>) {
        if (blocked == configStore.config.value.blockedRelays) return
        configStore.update { it.copy(blockedRelays = blocked) }
        _blockedThisVisit.value = true
        WebSocketClient.blocklistChanged()
        refreshSuggestions()
        blockedPending = true
        blockedJob?.cancel()
        blockedJob = viewModelScope.launch {
            delay(2_000)
            publishBlocked()
        }
    }

    private fun publishBlocked() {
        if (!blockedPending) return
        blockedPending = false
        nostrService.publishBlockedRelayList()
    }

    fun ownRelay(cfg: HavenConfig): String = if (isOwner) cfg.macRelayWssURL else ""

    /** The owner's Vault relay and DM inbox: pinned on the owner's page only; they take the owner's DMs (#3939). */
    fun pinned(cfg: HavenConfig): List<String> = if (isOwner) RelayDraft.pinned(cfg) else emptyList()

    /**
     * "Use your published lists" (#3939 step 5): this account's device copy becomes its published lists again, and
     * the page opens on them. Nothing is published.
     */
    fun usePublished() {
        val published = lastPublished ?: return
        if (configStore.config.value.activeOrOwnerNpub() != accountNpub) return
        nostrService.usePublishedRelayLists(accountNpub, published)
        _repairOffered.value = false
        editLog.clear()
        _saveReport.value = emptyList()
        _notPublished.value = emptyList()
        lookUp()
    }

    /** Changes the draft; nothing is written until [save]. */
    fun edit(change: (RelayDraft.State) -> RelayDraft.State) {
        val state = _draft.value ?: return
        val next = change(state)
        if (next == state) return
        editLog.add(change)
        _draft.value = next
        // Only relays with no speed yet, so the timed rows keep their dots.
        probe(RelayMatrix.needingProbe(next.layout.map { it.url }, _results.value.keys))
    }

    /** A dot tap: [on] is decided now, so a tap made while checking lands as it was made (D1). */
    fun toggle(key: String, job: Job) {
        val state = _draft.value ?: return
        set(key, job, job !in RelayDraft.jobs(state.draft, key))
    }

    fun set(key: String, job: Job, on: Boolean) = edit { RelayDraft.set(it, key, job, on) }
    fun remove(key: String) = edit { RelayDraft.remove(it, key) }
    fun undo(key: String) = edit { RelayDraft.undo(it, key) }
    fun add(url: String, jobs: Set<Job>) = edit { RelayDraft.add(it, url, jobs) }
    fun setOwnJob(url: String, job: Job, on: Boolean) = edit { RelayDraft.setJob(it, url, job, on) }
    /** Simple screen: one relay's My posts + Mentions switch ([com.nostrvault.relay.RelaysSimple]). */
    fun setPublic(key: String, on: Boolean) = edit { com.nostrvault.relay.RelaysSimple.settingPublic(it, key, on) }
    /** The health fix, after its confirm: the recommended relays added, then Save publishes (Logen Q1). */
    fun fixAndPublish(next: RelayDraft.State, confirmedNoList: Boolean = false) {
        if (_draft.value == null) return
        _draft.value = next // save() clears the edit log, so nothing replays this
        save(confirmedNoList)
    }

    /** The relay page's Remove from all lists. */
    fun removeFromAll(key: String) = edit { RelaysPageModel.removeFromAll(it, key) }
    /** Undo on a struck-through row of one list. */
    fun undo(key: String, list: RelaysPageModel.RelayList) = edit { RelaysPageModel.undo(it, key, list) }

    /** Simple screen: "Use recommended relays". */
    fun useRecommended() = edit(com.nostrvault.relay.RelaysSimple::usingRecommended)

    fun resetSearch() = edit {
        RelayDraft.resetSearch(it, com.nostrvault.data.model.DEFAULT_SEARCH_RELAYS, pinned(configStore.config.value))
    }

    /** [confirmedNoList]: the user confirmed publishing a first relay list ([RelayDraft.Plan.relayListConfirmable]). */
    fun plan(confirmedNoList: Boolean = false): RelayDraft.Plan? {
        val state = _draft.value ?: return null
        // The Vaults' entries are their switches' (Desktop Vaults P7): Save carries them, never adds the old slot.
        return RelayDraft.plan(state, ownRelay = "", ownInbox = "", confirmedNoList = confirmedNoList)
    }

    /** The one place the relay lists are written and published. */
    fun save(confirmedNoList: Boolean = false) {
        val state = _draft.value ?: return
        val plan = plan(confirmedNoList) ?: return
        // Saved and signed as the account the page opened on, never the one switched to since (#3939).
        if (configStore.config.value.activeOrOwnerNpub() != accountNpub) {
            _saveReport.value = listOf(RelaysPageModel.Words.notSaved(RelaysPageModel.Words.RELAY_LIST, RelayListPublish.ACCOUNT_CHANGED))
            return
        }
        // The last Save of the same list isn't answered yet: what is published isn't known. The edits stay.
        val waiting = buildList {
            if (plan.relayListTags != null && lastSave.isWaiting(accountNpub, ListKind.RELAYS)) add(RelaysPageModel.Words.RELAY_LIST)
            if (plan.dmRelays != null && lastSave.isWaiting(accountNpub, ListKind.DMS)) add(RelaysPageModel.Words.DM_INBOX)
        }
        if (waiting.isNotEmpty()) {
            _saveReport.value = waiting.map { RelaysPageModel.Words.notSaved(it, RelaySaveTrail.WAITING) }
            return
        }
        configStore.update { RelaySaveConfig.saved(it, accountNpub, state, plan, System.currentTimeMillis() / 1000) }
        _notPublished.value = emptyList()
        editLog.clear()
        _saveReport.value = buildList {
            if (plan.relayListHeld) add("${RelaysPageModel.Words.RELAY_LIST}: ${RelaysPageModel.Words.HELD}")
            if (plan.dmListHeld) add("${RelaysPageModel.Words.DM_INBOX}: ${RelaysPageModel.Words.HELD}")
        }
        val report = { name: String, why: String? ->
            _saveReport.update { it + if (why == null) RelaysPageModel.Words.published(name) else RelaysPageModel.Words.notSaved(name, why) }
        }
        val p = state.published
        // A publish that fails keeps the edit on this device: held again, so reopening doesn't undo it (D5).
        val saved = RelayDraft.saved(state, plan)
        _draft.value = saved
        val notPublished = { name: String, refused: (RelayDraft.State) -> RelayDraft.State, hold: (HavenConfig, Long) -> HavenConfig ->
            { why: String? ->
                report(name, why)
                if (why != null) {
                    // On main, where the page's edits are made.
                    viewModelScope.launch { _draft.value = _draft.value?.let(refused) }
                    _notPublished.update { it + (name to why) }
                    configStore.update { RelaySaveConfig.held(it, accountNpub, System.currentTimeMillis() / 1000, hold) }
                }
            }
        }
        // Save edits the newest copy, fetched now; the published copy the screen opened with is what it changed.
        plan.relayListTags?.let {
            lastSave.began(accountNpub, ListKind.RELAYS)
            val settled = notPublished("Relay list", { s -> RelaySaveTrail.relayListRefused(s, saved.published, p) }) { c, now -> c.copy(relayListHeldAt = now) }
            val onDone = { why: String? ->
                lastSave.settled(accountNpub, ListKind.RELAYS, signedAt(why) { it.relayListUpdatedAt })
                settled(why)
            }
            // A first list after the confirm: published only while Save's own lookup still finds none.
            if (!p.relayListKnown) nostrService.publishFirstRelayList(it, onDone, account = accountHex)
            else nostrService.publishOwnerRelayListTagsImpl(it, before = p.relayListBefore, openedAt = p.relayListAt, onDone = onDone, account = accountHex)
        }
        plan.dmRelays?.let {
            lastSave.began(accountNpub, ListKind.DMS)
            val settled = notPublished("DM inbox", { s -> RelaySaveTrail.dmListRefused(s, saved.published, p) }) { c, now -> c.copy(dmRelaysHeldAt = now) }
            val onDone = { why: String? ->
                lastSave.settled(accountNpub, ListKind.DMS, signedAt(why) { it.dmRelaysUpdatedAt })
                settled(why)
            }
            // A first DM inbox list after the confirm: published only while Save's own lookup still finds none.
            if (!p.dmListKnown) nostrService.publishFirstDMRelayList(it, onDone, account = accountHex)
            else nostrService.publishDMRelayList(it, before = p.dmsBefore, openedAt = p.dmListAt, onDone = onDone, account = accountHex)
        }
    }

    /** created_at of the list just posted, as stampOwnRelayListPost put it in the config; null when it didn't go out. */
    private fun signedAt(why: String?, stamp: (AccountRelayLists) -> Long?): Long? =
        if (why != null) null else stamp(configStore.config.value.relayListsFor(accountNpub))

    // ── Probe ────────────────────────────────────────────────────

    /** Times [urls] that have no speed yet: one being probed, or a fresh one from [RelayProbeCache], is left alone. */
    fun probe(urls: List<String>) {
        for (url in urls) {
            val key = RelayMatrix.key(url)
            if (key in _results.value) continue
            _results.update { it + (key to RelayProbeResult.Probing) }
            viewModelScope.launch {
                // One retry before calling a relay down.
                var result = measure(url)
                if (result is RelayProbeResult.Unreachable) {
                    delay(1_500)
                    result = measure(url)
                }
                RelayProbeCache.put(key, result)
                _results.update { it + (key to result) }
            }
        }
    }

    /** "Check now" on a relay's page: forget its speed and time it again. */
    fun recheck(url: String) {
        val key = RelayMatrix.key(url)
        if (_results.value[key] == RelayProbeResult.Probing) return
        _results.update { it - key }
        probe(listOf(url))
    }

    private suspend fun measure(url: String): RelayProbeResult = withContext(Dispatchers.IO) {
        val answered = CompletableDeferred<Long>()
        val start = System.nanoTime()
        val socket = try {
            WebSocketClient.sharedClient.newWebSocket(
                Request.Builder().url(url).build(),
                object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        webSocket.send("""["REQ","nv-probe",{"kinds":[0],"limit":1}]""")
                    }
                    override fun onMessage(webSocket: WebSocket, text: String) {
                        answered.complete(System.nanoTime())
                    }
                    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                        answered.completeExceptionally(RelayProbeFailure(response?.code, t))
                    }
                },
            )
        } catch (e: Exception) {
            return@withContext RelayProbeResult.Unreachable(RelayFailReason.text(null, e))
        }
        var why = RelayFailReason.noAnswer(6)
        val end = try {
            withTimeoutOrNull(6_000) { answered.await() }
        } catch (e: Exception) {
            why = (e as? RelayProbeFailure)?.let { RelayFailReason.text(it.httpStatus, it.cause) } ?: RelayFailReason.text(null, e)
            null
        }
        socket.cancel()
        if (end == null) RelayProbeResult.Unreachable(why)
        else RelayProbeResult.Answered(((end - start) / 1_000_000).toInt())
    }

    override fun onCleared() {
        blockedJob?.cancel()
        publishBlocked()
        super.onCleared()
    }
}
