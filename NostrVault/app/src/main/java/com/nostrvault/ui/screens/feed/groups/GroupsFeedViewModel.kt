package com.nostrvault.ui.screens.feed.groups

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupsFeedPage
import com.nostrvault.data.model.groups.GroupsFeedPlaces
import com.nostrvault.data.model.groups.GroupsFeedPost
import com.nostrvault.data.model.groups.GroupsFeedRoom
import com.nostrvault.data.model.groups.GroupsFeedSpot
import com.nostrvault.data.model.groups.RelayService
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.ZapSendService
import com.nostrvault.service.groups.GroupRelays
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.service.groups.GroupsFeedBook
import com.nostrvault.service.groups.GroupsFeedFiles
import com.nostrvault.service.groups.GroupsFeedLive
import com.nostrvault.service.groups.GroupsFeedReader
import com.nostrvault.service.groups.RelayPageChecks
import com.nostrvault.service.groups.RelayChats
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.components.ZapFlight
import com.nostrvault.ui.navigation.GroupsFeedVisit
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.feed.relays.RelaysFeedPosted
import com.nostrvault.ui.screens.NoteRowActions
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull

/**
 * The Groups feed: which group relay is open, what it has, and its posts
 * ([GroupsFeedReader]). What the bar and the row show ([page]) is worked out
 * off the main thread from what [GroupService] already holds, apart from the
 * posts, so a post coming in doesn't redraw them. Filtered by your Web of
 * Trust like Global and the Relays feed. Names, pictures and reactions come
 * the usual way. Apple twin: GroupsFeedStore.swift.
 */
@OptIn(ExperimentalCoroutinesApi::class)
@HiltViewModel
class GroupsFeedViewModel @Inject constructor(
    @ApplicationContext context: Context,
    private val groups: GroupService,
    chats: GroupRelays,
    voice: GroupVoiceService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val feedService: FeedService,
    private val zapSendService: ZapSendService,
    private val notificationManager: NotificationManager,
    private val pendingPostManager: PendingPostManager,
) : ViewModel(), NoteRowActions {
    /** One thing at a time, never on the main thread: the reader, its files, and the page. */
    private val queue = Dispatchers.Default.limitedParallelism(1)
    private val files = GroupsFeedFiles(context.filesDir)
    private val checks = RelayPageChecks()

    private val live = GroupsFeedLive(
        viewModelScope, queue, plays = checks::plays, allows = RelayPageChecks::allows, blocked = { feedService.blockedHexForActiveAccount() },
    )
    private val reader = GroupsFeedReader(
        viewModelScope, queue, files,
        connect = { WebSocketClient(it, CoroutineScope(SupervisorJob() + Dispatchers.IO), answersAuth = true) },
        verify = { VerifiedEvents.verify(it) },
        neverConnect = { RelayBlocklist.isBlocked(it) },
        gate = ::gate,
        events = object : GroupsFeedReader.Events {
            override fun arrived(posts: List<Pair<FeedNote, JsonObject>>) {
                for ((note, json) in posts) feedService.cacheRawEvent(note.id, json.toString())
            }
            override fun found(relay: String, notes: Boolean, media: Boolean, complete: Boolean) =
                change { it.found(notes, media, complete, relay) }
            override fun stream(relay: String, event: JsonObject) { liveStream(event)?.let { live.heard(relay, it) } }
            override fun streamsListed(relay: String) = live.listed(relay)
        },
    )

    internal val posts: StateFlow<GroupsFeedReader.State> = reader.state
    internal val streams: StateFlow<GroupsFeedLive.State> = live.state

    private val _page = MutableStateFlow(GroupsFeedPage())
    val page: StateFlow<GroupsFeedPage> = _page.asStateFlow()

    /** Whose places these are, and the places. Changed on [queue] only. */
    private data class Place(val account: String, val places: GroupsFeedPlaces)
    private val place = MutableStateFlow(Place("", GroupsFeedPlaces()))

    private val showing = MutableStateFlow(false)
    /** The Feed tab was tapped while this feed shows: up to the top, or read it again when there. */
    val toTop = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

    val account: StateFlow<String> = configStore.activeAccountHexPubkey
    val profiles = nostrService.profiles
    val likedEventIds = feedService.likedEventIds
    val repostedEventIds = feedService.repostedEventIds
    /** Your account can sign, so it can join a voice room. */
    val canSign: Boolean get() = groups.sending.canSign

    init {
        viewModelScope.launch(queue) {
            account.collect { hex ->
                if (hex.isNotEmpty()) GroupsFeedFiles.inUse(hex)
                place.value = Place(hex, files.places(hex))
            }
        }
        viewModelScope.launch(queue) {
            combine(
                combine(groups.entries, groups.states, groups.listLoaded, groups.relayPages.entries, ::GroupsNow),
                combine(chats.relays, voice.state, ::Pair),
                live.state, place, account,
            ) { now, (chats, room), streams, place, account -> page(now, chats, room, streams, place, account) }
                .conflate().filterNotNull().collect { _page.value = it }
        }
        // Someone's first group: Groups joins the starred feeds, once.
        viewModelScope.launch {
            groups.entries.first { it.isNotEmpty() }
            FeedMenuSettings.offerGroups()
        }
        // A relay asked for from its chats or its page.
        viewModelScope.launch(queue) {
            GroupsFeedVisit.asked.filterNotNull().collect { ask ->
                place.first { it.account.isNotEmpty() }
                if (GroupsFeedVisit.asked.compareAndSet(ask, null)) go(ask.relay, ask.feed?.let { GroupsFeedSpot(feed = it) })
            }
        }
        // What is open, read for as long as it shows.
        viewModelScope.launch {
            combine(showing, page, account) { on, p, hex -> if (on && p.relay != null && hex.isNotEmpty()) Triple(p.relay.url, p.address.orEmpty(), hex) else null }
                .distinctUntilChanged()
                .collect { at ->
                    if (at == null) return@collect reader.leave()
                    // The relay on screen is the one to come back to, whichever way it was picked.
                    if (place.value.places.relay != at.first) open(at.first)
                    reader.start(at.first, at.second, at.third)
                }
        }
        viewModelScope.launch {
            configStore.config.map { it.blockedRelays }.distinctUntilChanged().drop(1).collect {
                reader.neverConnectChanged()
                val now = page.value
                if (showing.value && now.relay != null) reader.start(now.relay.url, now.address.orEmpty(), account.value)
            }
        }
        // Who may show changed: your web, the shield, your blocks or muted words.
        viewModelScope.launch {
            combine(
                feedService.wotPubkeys, feedService.followedPubkeys,
                configStore.config.map { Triple(it.globalShowsEveryone, it.blockedForActiveAccount(), it.muteRulesForActiveAccount()) }.distinctUntilChanged(),
            ) { web, follows, rules -> Triple(web, follows, rules) }.drop(1).conflate().collect { reader.regate(); viewModelScope.launch(queue) { live.recheck() } }
        }
        // A post from this feed's composer, once the relay took it.
        viewModelScope.launch {
            RelaysFeedPosted.posts.collect { (note, relays) ->
                val here = page.value.relay?.url?.let(RelaysFeedRelays::normalize)
                if (here != null && here in relays) reader.posted(note)
            }
        }
        // What the relay runs, once a day and after its posts: its special feeds, and whether it streams.
        viewModelScope.launch {
            combine(showing, page, posts) { on, p, posts ->
                p.relay?.url?.takeIf { on && posts.address == p.address && posts.phase == GroupsFeedReader.Phase.READY }
            }.distinctUntilChanged().collect(::checkServices)
        }
    }

    private class GroupsNow(
        val entries: List<GroupList10009.Entry>,
        val states: Map<GroupRef, GroupService.GroupState>,
        val listLoaded: Boolean,
        val pages: Map<String, RelayPageStore.Entry>,
    )

    // ── The page (on queue) ──────────────────────────────────────────────

    /** Null: between two accounts, for a moment. */
    private fun page(
        now: GroupsNow, chats: List<RelayChats>, room: GroupVoiceService.State, streams: GroupsFeedLive.State, place: Place, account: String,
    ): GroupsFeedPage? {
        if (account.isEmpty()) return GroupsFeedPage()
        if (place.account != account) return null
        // Still the last account's groups: the saved place stands in.
        val mine = groups.account == account
        val entries = if (mine) now.entries else emptyList()
        // In the order Messages shows them, so the two never disagree.
        val urls = GroupsFeedPage.relays(entries.map { it.ref.relayUrl }, chats.map { it.url })
        val isKnown = mine && (now.listLoaded || urls.isNotEmpty())
        fun relay(url: String) = now.pages[url]?.info.let { GroupsFeedPage.Relay(url, RelayPageStore.name(url, it), it?.iconUrl) }

        val base = GroupsFeedPage(relays = urls.map(::relay), isKnown = isKnown)
        val url = place.places.current(if (isKnown) urls else null) ?: return base
        val here = entries.filter { it.ref.relayUrl == url }
        val inRoom = room as? GroupVoiceService.State.InRoom
        val rooms = here.filter { now.states[it.ref]?.voice?.hasRoom == true }.map { entry ->
            val state = now.states[entry.ref]
            // In the room, LiveKit knows first; the relay's list can lag a few seconds.
            val people = inRoom?.takeIf { it.ref == entry.ref }?.people?.mapNotNull { it.pubkey } ?: state?.live.orEmpty()
            GroupsFeedRoom(entry.ref, com.nostrvault.ui.screens.groups.GroupsViewModel.displayName(entry, state), state?.info?.pictureUrl, people.distinct())
        }
        // Without all of its groups' answers the saved button stays.
        val told = rooms.isNotEmpty() || (here.isNotEmpty() && here.all { now.states[it.ref]?.info != null })
        val places = if (told) place.places.voice(rooms.isNotEmpty(), url) else place.places
        change { places }
        val answer = now.pages[url]?.answer
        val isLive = streams.relay == url && streams.live.isNotEmpty()
        val tabs = places.tabs(url, streams = isLive || answer?.services.orEmpty().contains(RelayService.STREAMING))
        return base.copy(
            relay = relay(url), spot = places.spot(url, tabs), tabs = tabs, feeds = GroupsFeedPage.feeds(answer), isLive = isLive,
            rooms = rooms.sortedWith(GroupsFeedRoom.ORDER), hasUnread = chats.any { it.url == url && it.newCount > 0 },
        )
    }

    /** On [queue]. Saved when it changed. */
    private fun change(edit: (GroupsFeedPlaces) -> GroupsFeedPlaces) {
        val now = place.value
        val next = edit(now.places)
        if (next == now.places || now.account.isEmpty()) return
        place.value = now.copy(places = next)
        files.save(next, now.account)
    }

    private fun go(relay: String, spot: GroupsFeedSpot?) = change { it.opening(relay, spot, System.currentTimeMillis()) }

    // ── What the screen does ─────────────────────────────────────────────

    /** Opens [relay] where you last were on it. */
    fun open(relay: String) { viewModelScope.launch(queue) { go(relay, null) } }
    fun open(spot: GroupsFeedSpot) { page.value.relay?.let { r -> viewModelScope.launch(queue) { go(r.url, spot) } } }

    /** The feed is on screen, or left it. */
    fun show(on: Boolean) {
        if (on) groups.start()
        showing.value = on
    }

    fun reload() = reader.reload()
    fun older() = reader.older()
    fun isAtTop(now: Boolean) = reader.isAtTop(now)
    fun showWaiting() = reader.showWaiting()
    fun showsMedia(now: Boolean) = reader.showsMedia(now)
    fun lookUp(ids: List<String>) = reader.lookUp(ids)
    fun recheckLive() { viewModelScope.launch(queue) { live.recheck() } }
    fun fetchProfiles(pubkeys: List<String>) = nostrService.fetchMissingProfiles(pubkeys)

    /** Where a post started here goes, as of now. */
    fun postsTo(): GroupsFeedPost = GroupsFeedPost.from(page.value) { RelayBlocklist.isBlocked(it) }

    /** The same, followed: Post hides when the relay goes on Never Connect. */
    val post: Flow<GroupsFeedPost> = combine(page, configStore.config.map { it.blockedRelays }.distinctUntilChanged()) { page, blocked ->
        GroupsFeedPost.from(page) { RelayBlocklist.isBlocked(it, blocked) }
    }.distinctUntilChanged()

    private var checking: Job? = null
    private fun checkServices(relay: String?) {
        checking?.cancel()
        if (relay == null || groups.relayPages.answer(relay) != null) return
        checking = viewModelScope.launch {
            if (!RelayPageChecks.allows(relay)) return@launch
            val info = checks.info(relay).first ?: return@launch
            groups.relayPages.remember(info, relay)
            val result = checks.run(relay, info)
            if (result.complete) groups.relayPages.keep(result.answer, relay)
        }
    }

    private fun gate() = GroupsFeedBook.Gate(
        trust = feedService.globalTrustSet(), blocked = feedService.blockedHexForActiveAccount(),
        mutes = configStore.config.value.muteRulesForActiveAccount(), me = nostrService.activeHexPubkey,
    )

    private fun liveStream(event: JsonObject): LiveStream? {
        fun text(key: String) = (event[key] as? JsonPrimitive)?.contentOrNull
        val at = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
        val tags = (event["tags"] as? JsonArray).orEmpty().map { t -> (t as? JsonArray).orEmpty().map { (it as? JsonPrimitive)?.contentOrNull.orEmpty() } }
        if (text("kind") != LiveStream.KIND.toString()) return null
        return LiveStream.from(text("pubkey") ?: return null, at, tags)
    }

    override fun onCleared() {
        reader.closeNow()
        super.onCleared()
    }

    // ── Row actions (same services as the Relays feed) ───────────────────

    override val avatarMenu = com.nostrvault.ui.components.avatarMenuActions(feedService, ::isOwnNote)
    override fun isOwnNote(pubkey: String): Boolean = pubkey == nostrService.activeHexPubkey
    override fun quotedNoteFor(identifier: String): FeedNote? = posts.value.quoted[identifier] ?: feedService.quotedNoteFor(identifier)
    override fun likeNote(noteId: String) { viewModelScope.launch { feedService.likeNote(noteId) } }
    override fun repostNote(noteId: String) = pendingPostManager.startRepost(noteId, feedService)
    override val defaultZapSats: Int get() = com.nostrvault.ui.components.quickZapSats(configStore.config.value.defaultZapAmount)

    override fun zapNote(noteId: String, notePubkey: String, amount: Int, comment: String) {
        val sats = amount.coerceAtLeast(1)
        viewModelScope.launch {
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(nostrService.profiles.value, notePubkey), sats) {
                zapSendService.zapNote(noteId, notePubkey, sats, message = comment)
            }.onSuccess { ZapFlight.launch(noteId) }
        }
    }

    /** Rows are not in the feed's note list; thread and compose screens look notes up there. */
    fun cacheNote(note: FeedNote) = feedService.cacheNote(note)
}
