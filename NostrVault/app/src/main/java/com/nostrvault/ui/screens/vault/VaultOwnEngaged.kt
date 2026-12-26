package com.nostrvault.ui.screens.vault

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.LocalRelaySearchPlan
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.BookmarkList
import com.nostrvault.service.BookmarkService
import com.nostrvault.service.FeedService
import com.nostrvault.service.GlobalSearchSession
import com.nostrvault.service.NostrService
import com.nostrvault.service.keepNoteLocally
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.concurrent.ConcurrentHashMap

/**
 * The other people's notes that are yours to search in the Vault: the ones any
 * account on this device liked, reposted or bookmarked. Your own posts and
 * replies come from the relay walk ([VaultSearchModel]); these are gathered
 * once per open search and then matched in memory on every query.
 *
 * [load] answers from this device alone: what the app already knows
 * ([FeedService.likedEventIds], [FeedService.repostedEventIds]), the accounts'
 * own kind 7 / 6 / 16 events on its relay, and their kind 10003 lists. Notes
 * that are no longer here (old ones are deleted) are then fetched from relays
 * in the background and join [found] as they come; no search waits for them.
 *
 * No signer is ever asked: private bookmarks count only for an account that
 * already opened them ([BookmarkService.openedPrivate]).
 */
internal class VaultOwnEngaged(
    private val scope: CoroutineScope,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val bookmarkService: BookmarkService?,
) {
    /** The notes, and which of your accounts liked, reposted or bookmarked each. */
    data class Engaged(val notes: List<FeedNote> = emptyList(), val accounts: Map<String, Set<String>> = emptyMap())

    private val _found = MutableStateFlow(Engaged())
    /** Everything found so far; grows while the background fetch runs. */
    val found: StateFlow<Engaged> = _found.asStateFlow()

    private val byId = LinkedHashMap<String, FeedNote>()
    private val byAccount = HashMap<String, MutableSet<String>>()

    private val local = scope.async(Dispatchers.IO, start = CoroutineStart.LAZY) {
        try {
            val missing = readLocal()
            scope.launch(Dispatchers.IO) {
                try { fetchMissing(missing) } catch (e: CancellationException) { throw e } catch (_: Exception) { }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    /** What this device holds, read once and kept. */
    suspend fun load(): Engaged {
        local.await()
        return found.value
    }

    /** What the local read could not find: public ids, and each account's bookmarks. */
    private class Missing(val ids: List<String>, val bookmarks: Map<String, BookmarkService.Saved>)

    private suspend fun readLocal(): Missing {
        val accounts = accounts(nostrService)
        val active = nostrService.configStore.activeAccountHexPubkey.value.lowercase()
        val routes = phoneRoutes()
        val ids = LinkedHashSet<String>()
        for (me in accounts) {
            val own = coroutineScope {
                routes.map { url -> async { ownEngagement(me) { nostrService.queryRawEvents(listOf(it), listOf(url), timeoutMs = 8_000L) } } }
                    .awaitAll().flatten()
            }
            val known = if (me == active) feedService.likedEventIds.value + feedService.repostedEventIds.value else emptySet()
            for (id in (targetsOf(own, me) + known).filter(HEX64::matches)) { ids += id; credit(id, me) }
        }
        val missing = LinkedHashSet<String>()
        for (id in ids) feedService.findNote(id)?.let { add(it) } ?: missing.add(id)
        for (chunk in missing.chunked(ID_CHUNK)) {
            eventsById(chunk, routes).forEach { obj -> noteOf(obj)?.let { add(it); missing -= it.id } }
        }
        val bookmarks = HashMap<String, BookmarkService.Saved>()
        val service = bookmarkService
        if (service != null) for (me in accounts) {
            val saved = service.savedEntries(me, routes)
            val here = service.fetch(saved.entries, routes)
            for ((_, ev) in here) addBookmarked(ev, me)
            bookmarks[me] = saved.copy(entries = saved.entries.filter { it !in here })
        }
        publish()
        return Missing(missing.toList(), bookmarks)
    }

    private suspend fun fetchMissing(missing: Missing) {
        val relays = nostrService.configStore.config.value.readRelays.take(RELAY_COUNT) - phoneRoutes().toSet()
        // Newest likes first, as they were read. An id no relay had isn't asked for again until the app restarts.
        val wanted = missing.ids.filter { it !in unanswered }.take(FETCH_LIMIT)
        var kept = 0
        for (chunk in wanted.chunked(ID_CHUNK)) {
            if (relays.isEmpty()) break
            var answered = false
            val events = nostrService.queryRawEvents(listOf(idFilter(chunk)), relays, timeoutMs = 8_000L, onAnswered = { answered = true })
            val real = events.filter { it.id() in chunk && HavenBridge.verifyEvent(it.toString()) }
            real.forEach { obj ->
                noteOf(obj)?.let { add(it) }
                // A copy for next time, a few at a time: the relay's rate limit is shared with what you do now.
                if (kept < KEEP_LIMIT) { feedService.keepNoteLocally(obj.toString()); kept++ }
            }
            if (answered) unanswered += chunk - real.mapNotNull { it.id() }.toSet()
            if (real.isNotEmpty()) publish()
        }
        val service = bookmarkService ?: return
        for ((me, left) in missing.bookmarks) {
            // The account's relays may hold a newer list than this device does.
            val newer = service.savedEntries(me, service.listRelays(me))
            val entries = (left.entries + newer.entries.filter { !holds(it, me) }).distinct()
            // Private in either read stays private: its id must never reach a read relay, even if the list has changed since.
            // So does whatever the newest list doesn't show: it may be in the locked part, which can't be read here.
            var unshown = entries - newer.entries.toSet()
            if (left.at > newer.at) unshown = unshown + (entries - left.entries.toSet())
            val got = service.events(entries, me, left.private + newer.private + unshown)
            for ((_, ev) in got) addBookmarked(ev, me)
            if (got.isNotEmpty()) publish()
        }
    }

    private fun holds(entry: BookmarkList.Entry, me: String): Boolean =
        entry is BookmarkList.Entry.Event && entry.id in byId && byAccount[entry.id]?.contains(me) == true

    private fun addBookmarked(ev: com.nostrvault.service.NostrEvent, me: String) {
        add(FeedNote.fromEvent(ev.id, ev.pubkey, ev.content, ev.tags, ev.createdAt, ev.kind))
        credit(ev.id, me)
    }

    private fun add(note: FeedNote) { byId.putIfAbsent(note.id, note) }
    private fun credit(id: String, me: String) { byAccount.getOrPut(id) { LinkedHashSet() } += me }

    private fun publish() {
        _found.value = Engaged(byId.values.toList(), byAccount.filterKeys { it in byId }.mapValues { it.value.toSet() })
    }

    private suspend fun eventsById(ids: List<String>, urls: List<String>): List<JsonObject> =
        runCatching { nostrService.queryRawEvents(listOf(idFilter(ids)), urls) }
            .onFailure { if (it is CancellationException) throw it }
            .getOrDefault(emptyList()).filter { it.id() in ids }

    private fun phoneRoutes(): List<String> {
        // The walk's routes: outbox, follows' notes, notes tagging you.
        val base = nostrService.configStore.config.value.nostrURL ?: return emptyList()
        return GlobalSearchSession.READABLE_ROUTES.map { base.trimEnd('/') + it }
    }

    companion object {
        private val HEX64 = Regex("^[0-9a-f]{64}$")
        private const val ID_CHUNK = 100
        /** Most missing notes asked for per open search, and the relays asked. */
        private const val FETCH_LIMIT = 1_000
        private const val RELAY_COUNT = 6
        /** Most fetched notes saved on this device per open search. */
        private const val KEEP_LIMIT = 20

        /** Ids the relays answered for without having them, since the app started. */
        private val unanswered: MutableSet<String> = ConcurrentHashMap.newKeySet()

        /** Every account signed in on this device, the one in use first; lowercase hex. */
        fun accounts(nostrService: NostrService): List<String> {
            val active = nostrService.configStore.activeAccountHexPubkey.value.lowercase()
            val all = nostrService.configStore.config.value.allAccountNpubs().mapNotNull { nostrService.npubToHex(it)?.lowercase() }
            return (listOf(active) + all).filter { it.isNotEmpty() }.distinct()
        }

        private fun idFilter(ids: List<String>): String = "{\"ids\":[${ids.joinToString(",") { "\"$it\"" }}]}"

        /**
         * One page of [me]'s reactions (7) and reposts (6, 16), newest first.
         * Never more than [LocalRelaySearchPlan.PAGE_LIMIT]: asked for more,
         * the store answers with 250.
         */
        fun ownEngagementFilter(me: String, until: Long? = null): String =
            "{\"kinds\":[6,7,16],\"authors\":[\"$me\"],\"limit\":${LocalRelaySearchPlan.PAGE_LIMIT}" +
                (until?.let { ",\"until\":$it" } ?: "") + "}"

        /** All of [me]'s reactions and reposts on one route, page by page. */
        suspend fun ownEngagement(me: String, query: suspend (String) -> List<JsonObject>): List<JsonObject> {
            val out = LinkedHashMap<String, JsonObject>()
            var until: Long? = null
            var page = 0
            while (true) {
                val events = runCatching { query(ownEngagementFilter(me, until)) }
                    .onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
                    .sortedByDescending { it.createdAt() ?: 0L }
                page++
                val before = out.size
                for (event in events) event.id()?.let { out.putIfAbsent(it, event) }
                val step = LocalRelaySearchPlan.step(
                    received = events.size, newIds = out.size - before,
                    oldestCreatedAt = events.mapNotNull { it.createdAt() }.minOrNull(), pagesFetched = page, requestedUntil = until,
                )
                if (step !is LocalRelaySearchPlan.Step.Next) return out.values.toList()
                until = step.until
            }
        }

        private fun JsonObject.id(): String? = this["id"]?.jsonPrimitive?.contentOrNull
        private fun JsonObject.createdAt(): Long? = this["created_at"]?.jsonPrimitive?.longOrNull

        /**
         * The notes [events] point at: a reaction's or repost's target is its
         * last `e` tag (NIP-25, NIP-18). Only [me]'s events, only 64-hex ids,
         * and no dislikes ("-").
         */
        fun targetsOf(events: List<JsonObject>, me: String): Set<String> {
            val out = LinkedHashSet<String>()
            for (event in events) {
                val kind = event["kind"]?.jsonPrimitive?.intOrNull ?: continue
                if (kind != 6 && kind != 7 && kind != 16) continue
                if (event["pubkey"]?.jsonPrimitive?.contentOrNull != me) continue
                if (kind == 7 && event["content"]?.jsonPrimitive?.contentOrNull == "-") continue
                val tags = event["tags"]?.jsonArray ?: continue
                val target = tags.lastOrNull { tag ->
                    val parts = runCatching { tag.jsonArray }.getOrNull()
                    parts != null && parts.size >= 2 && parts[0].jsonPrimitive.contentOrNull == "e"
                }?.jsonArray?.get(1)?.jsonPrimitive?.contentOrNull?.lowercase()
                if (target != null && HEX64.matches(target)) out += target
            }
            return out
        }

        private fun noteOf(obj: JsonObject): FeedNote? = runCatching {
            FeedNote.fromEvent(
                id = obj["id"]!!.jsonPrimitive.content,
                pubkey = obj["pubkey"]!!.jsonPrimitive.content,
                content = obj["content"]?.jsonPrimitive?.contentOrNull.orEmpty(),
                tags = obj["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.contentOrNull.orEmpty() } }.orEmpty(),
                createdAt = obj["created_at"]!!.jsonPrimitive.longOrNull!!,
                kind = obj["kind"]!!.jsonPrimitive.content.toInt(),
            )
        }.getOrNull()
    }
}
