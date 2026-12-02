package com.nostrvault.ui.screens.vault

import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.BookmarkList
import com.nostrvault.service.BookmarkService
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * The other people's notes that are yours to search in the Vault: the ones you
 * liked, reposted or bookmarked. Your own posts and replies come from the
 * relay walk ([VaultSearchModel]); these are gathered once per open search and
 * then matched in memory on every query.
 *
 * Likes and reposts are read from what the app already knows
 * ([FeedService.likedEventIds], [FeedService.repostedEventIds]) and from your
 * own kind 7 / 6 / 16 events on this device's relay; bookmarks from your
 * kind 10003 list (public, plus the private part when it is already open).
 */
internal class VaultOwnEngaged(
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val bookmarkService: BookmarkService?,
) {
    /** The ids behind your likes and reposts, and your bookmark entries. */
    data class Targets(val ids: Set<String>, val bookmarks: List<BookmarkList.Entry>)

    private var loaded: List<FeedNote>? = null

    /** Every liked, reposted or bookmarked note, read once and kept. */
    suspend fun notes(): List<FeedNote> {
        loaded?.let { return it }
        val me = nostrService.configStore.activeAccountHexPubkey.value
        if (me.isEmpty()) return emptyList()
        val routes = phoneRoutes()
        val own = runCatching { nostrService.queryRawEvents(listOf(ownEngagementFilter(me)), routes, timeoutMs = 8_000L) }
            .getOrDefault(emptyList())
        val ids = feedService.likedEventIds.value + feedService.repostedEventIds.value + targetsOf(own, me)
        val bookmarks = bookmarkEntries()
        val byId = LinkedHashMap<String, FeedNote>()
        val missing = ArrayList<String>()
        for (id in ids) {
            val note = feedService.findNote(id)
            if (note != null) byId[id] = note else if (HEX64.matches(id)) missing += id
        }
        for (chunk in missing.chunked(ID_CHUNK)) {
            val filter = "{\"ids\":[${chunk.joinToString(",") { "\"$it\"" }}]}"
            runCatching { nostrService.queryRawEvents(listOf(filter), routes) }.getOrDefault(emptyList())
                .mapNotNull(::noteOf).filter { it.id in chunk }
                .forEach { byId.putIfAbsent(it.id, it) }
        }
        val service = bookmarkService
        if (bookmarks.isNotEmpty() && service != null) {
            runCatching { service.events(bookmarks) }.getOrDefault(emptyMap()).values.forEach { ev ->
                byId.putIfAbsent(ev.id, FeedNote.fromEvent(ev.id, ev.pubkey, ev.content, ev.tags, ev.createdAt, ev.kind))
            }
        }
        return byId.values.toList().also { loaded = it }
    }

    private fun phoneRoutes(): List<String> {
        // The walk's routes: outbox, follows' notes, notes tagging you.
        val base = nostrService.configStore.config.value.nostrURL ?: return emptyList()
        return com.nostrvault.service.GlobalSearchSession.READABLE_ROUTES.map { base.trimEnd('/') + it }
    }

    private suspend fun bookmarkEntries(): List<BookmarkList.Entry> {
        val service = bookmarkService ?: return emptyList()
        if (service.list.value == null) runCatching { service.refresh() }
        val list = service.list.value ?: return emptyList()
        val private = service.privateSet.value?.takeIf { it.first == list.id }?.second.orEmpty()
        return (BookmarkList.entries(list.tags) + private).distinct()
    }

    companion object {
        private val HEX64 = Regex("^[0-9a-f]{64}$")
        private const val ID_CHUNK = 100
        /** How many of your own reactions and reposts are read off this device's relay. */
        const val OWN_LIMIT = 2_000

        /** Your reactions (7) and reposts (6, 16) on this device's relay, newest first. */
        fun ownEngagementFilter(me: String): String =
            "{\"kinds\":[6,7,16],\"authors\":[\"$me\"],\"limit\":$OWN_LIMIT}"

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
