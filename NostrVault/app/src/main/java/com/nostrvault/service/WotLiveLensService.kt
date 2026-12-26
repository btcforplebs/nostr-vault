package com.nostrvault.service

import android.content.Context
import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.WotLiveBook
import com.nostrvault.data.model.WotLiveEvent
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.data.model.WotLiveSessions
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.components.NostrWebLinks
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Who on your web is live right now, for the WOT tab's live rings and its live
 * button: NIP-53 streams (kind 30311, `status live`) from your feed relays, and
 * HiveTalk rooms (people from its `/api/list-users`, kind 30312 from its two
 * relays). Read-only: nothing is posted, and no relay outside your own lists is
 * signed in to ([RelayAuthResponder]).
 *
 * Runs while the WOT tab's globe is on screen ([run]) and asks again on a calm
 * timer. Who was live is shown at once ([WotLiveBook]), and each answer as it
 * comes in: nothing waits for the slowest relay or room. iOS `WotLiveLensService`.
 */
@Singleton
class WotLiveLensService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val lookupPool: LookupSocketPool,
) {
    private companion object {
        const val TAG = "WotLiveLens"
        /** How often an open globe asks again (Logen: at least 60 s). */
        const val REFRESH_MS = 90_000L
        const val LOOKUP_TIMEOUT_MS = 10_000L
        /** HiveTalk rooms asked about per round, and how many at once. */
        const val MAX_ROOMS = 40
        const val ROOMS_AT_ONCE = 6
        /** Streams asked for by name each round. */
        const val MAX_NAMED = 50
        /** Answers come in bursts: one update for each. */
        const val PUBLISH_MS = 250L
        const val MAX_BODY = 1_000_000L
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val json = Json { ignoreUnknownKeys = true }
    private val http by lazy { ImageHttp.root.newBuilder().callTimeout(LOOKUP_TIMEOUT_MS, TimeUnit.MILLISECONDS).build() }
    private val file get() = File(context.cacheDir, "wot_live.json")

    private val _sessions = MutableStateFlow<List<WotLiveSession>>(emptyList())
    val sessions: StateFlow<List<WotLiveSession>> = _sessions.asStateFlow()

    private val _hasLooked = MutableStateFlow(false)
    /** A round has ended, so an empty list means nobody is live. */
    val hasLooked: StateFlow<Boolean> = _hasLooked.asStateFlow()

    /** Guards everything below. */
    private val lock = Any()
    private val book by lazy(::load)
    /** The newest 30312 per room name this round, so a spammer's names never pile up past one. */
    private val roomEvents = HashMap<String, WotLiveEvent>()
    private var announces: Map<String, WotLiveSessions.RoomAnnounce> = emptyMap()
    private var web: Set<String> = emptySet()
    private var webIndex: WotLiveSessions.PrefixIndex? = null
    private var publishing: Job? = null

    /**
     * Everyone on your web, at every hop. It grows as your follows and your
     * desktop Vault's ranking load: whoever is live in it shows right then.
     */
    suspend fun setWeb(next: Set<String>) = withContext(Dispatchers.Default) {
        synchronized(lock) {
            if (next == web) return@withContext
            web = next
            webIndex = null
        }
        publish()
    }

    /** Shows who was live, asks now, and then every [REFRESH_MS] until cancelled. */
    suspend fun run(): Unit = withContext(Dispatchers.Default) {
        publish()
        while (true) {
            refresh()
            delay(REFRESH_MS)
        }
    }

    // ── A round ──

    private fun now() = System.currentTimeMillis() / 1000

    /** Cut short (the tab went away) it is cancelled here: no answer isn't "not live". */
    private suspend fun refresh() = coroutineScope {
        synchronized(lock) { book.beginRound(now()); roomEvents.clear() }
        val streams = async { askStreams() }
        val announced = async { ask(WotLiveSessions.hiveRelays, "lens-hive", listOf("""{"kinds":[30312],"limit":300}"""), 30312) }
        // The rooms HiveTalk says are running, without waiting for the relays.
        val listed = get("list-rooms")?.let(WotLiveSessions::roomNames)
        val running = listed.orEmpty().distinct().take(MAX_ROOMS)
        askRooms(running)
        // Then the ones only announced; closed and private are skipped.
        announced.await()
        val all = synchronized(lock) {
            announces = WotLiveSessions.announces(roomEvents.values)
            WotLiveSessions.roomsToAsk(running, announces, now(), MAX_ROOMS)
        }
        askRooms(all - running.toSet())
        val everyRelayAnswered = streams.await()
        val saved = synchronized(lock) {
            if (listed != null) book.keepRooms(all.toSet())
            book.endRound(everyRelayAnswered)
            book.toSave(web, now())
        }
        publish()
        _hasLooked.value = true
        save(saved)
    }

    private suspend fun askStreams(): Boolean {
        val now = now()
        val filters = mutableListOf("""{"kinds":[${LiveStream.KIND}],"since":${WotLiveBook.since(now)},"limit":300}""")
        val known = synchronized(lock) { book.onAir(web, now) }.take(MAX_NAMED)
        if (known.isNotEmpty()) {
            fun list(values: List<String>) = json.encodeToString(values.distinct())
            filters += """{"kinds":[${LiveStream.KIND}],"authors":${list(known.map { it.authorPubkey })},"#d":${list(known.map { it.identifier })}}"""
        }
        return ask(configStore.config.value.activeFeedRelays, "lens", filters, LiveStream.KIND)
    }

    /** Asks each relay once; true when every one sent all it has. */
    private suspend fun ask(relays: List<String>, name: String, filters: List<String>, kind: Int): Boolean = coroutineScope {
        val urls = relays.distinctBy(LookupSocketPool::relayKey)
        val subId = "$name-${System.nanoTime().toString(36)}"
        urls.map { url -> async { lookupPool.query(url, subId, filters, LOOKUP_TIMEOUT_MS) { take(it, kind) } } }
            .awaitAll().let { ends -> ends.isNotEmpty() && ends.all { it == LookupSocketPool.Outcome.EOSE } }
    }

    private fun take(message: String, kind: Int) {
        val event = parse(message, kind) ?: return
        val shows = synchronized(lock) {
            if (kind == LiveStream.KIND) {
                book.take(event, now()) && event.stream?.hostPubkey in web
            } else {
                val room = WotLiveSessions.value("room", event.tags) ?: return
                if ((roomEvents[room]?.createdAt ?: Long.MIN_VALUE) < event.createdAt) roomEvents[room] = event
                false
            }
        }
        if (shows) publishSoon()
    }

    private fun parse(message: String, kind: Int): WotLiveEvent? = try {
        val frame = json.parseToJsonElement(message) as? JsonArray
        if (frame == null || frame.size < 3 || frame[0].jsonPrimitive.content != "EVENT") null
        else frame[2].jsonObject.let { event ->
            if (event.getValue("kind").jsonPrimitive.content.toIntOrNull() != kind) null
            else WotLiveEvent(
                id = event.getValue("id").jsonPrimitive.content,
                pubkey = event.getValue("pubkey").jsonPrimitive.content,
                createdAt = event.getValue("created_at").jsonPrimitive.content.toLong(),
                tags = event.getValue("tags").jsonArray.map { tag -> tag.jsonArray.map { it.jsonPrimitive.content } },
            )
        }
    } catch (e: RuntimeException) {
        Log.w(TAG, "unparseable relay message: ${e.message}")
        null
    }

    /** Who is in each room, a few rooms at a time; each shows as it answers. */
    private suspend fun askRooms(names: List<String>) = coroutineScope {
        val turns = Semaphore(ROOMS_AT_ONCE)
        for (name in names) launch {
            turns.withPermit {
                // No answer keeps who was there, until WotLiveBook.ROOM_FRESH.
                val people = get("list-users", "roomName" to name) ?: return@withPermit
                synchronized(lock) { book.setRoom(name, WotLiveSessions.pubkeys(people, HavenBridge::decodeNpub), now()) }
                publishSoon()
            }
        }
    }

    /** A HiveTalk answer; null when there was none. */
    private suspend fun get(path: String, query: Pair<String, String>? = null): String? {
        val url = (WotLiveSessions.HIVE_API + path).toHttpUrl().newBuilder()
            .apply { query?.let { (name, value) -> addQueryParameter(name, value) } }.build()
        val request = Request.Builder().url(url).header("Accept", "application/json").build()
        return runInterruptible(Dispatchers.IO) {
            try {
                http.newCall(request).execute().use { if (it.code == 200) it.peekBody(MAX_BODY).string() else null }
            } catch (_: IOException) {
                null
            }
        }
    }

    // ── Showing ──

    private fun publishSoon() = synchronized(lock) {
        if (publishing != null) return@synchronized
        publishing = scope.launch {
            delay(PUBLISH_MS)
            synchronized(lock) { publishing = null }
            publish()
        }
    }

    private fun publish() {
        val next = synchronized(lock) {
            val now = now()
            val blocked = configStore.config.value.blockedForActiveAccount().mapNotNullTo(HashSet()) { nostrService.npubToHex(it) }
            val streams = WotLiveSessions.streams(book.streamEvents, web, blocked, now) { NostrWebLinks.forStream(it)?.url }
            val rooms = book.freshRooms(now)
            val index = if (rooms.isEmpty()) null else webIndex ?: WotLiveSessions.PrefixIndex(web).also { webIndex = it }
            val next = streams + rooms.mapNotNull { (name, people) ->
                WotLiveSessions.room(name, people, announces[name], index!!, blocked)
            }
            if (next == _sessions.value) return
            _sessions.value = next
            next
        }
        // Their names and pictures, so a ring never waits on a stand-in.
        val people = next.flatMap { it.members }.distinct()
        if (people.isNotEmpty()) nostrService.fetchMissingProfiles(people)
    }

    // ── Disk ──

    private fun load(): WotLiveBook = runCatching { json.decodeFromString<WotLiveBook>(file.readText()) }.getOrElse { WotLiveBook() }

    /** Small: only who on your web is on air, and the rooms. */
    private suspend fun save(saved: WotLiveBook) = withContext(Dispatchers.IO) {
        runCatching {
            val part = File(file.path + ".part")
            part.writeText(json.encodeToString(saved))
            part.renameTo(file)
        }
        Unit
    }
}
