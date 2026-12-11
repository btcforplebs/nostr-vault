package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.data.model.FeedNote
import com.nostrvault.service.NostrService
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * A thread's notes through the engine (lane D-L): for each asked note, the
 * engine asks the replies route (your read relays, 3 of the author's read
 * relays, the hint) for its replies, reactions, reposts and zaps, and the
 * note itself when nothing here has it (hint, then 3 of the author's write
 * relays, then the indexers). The author's relay list comes from the
 * directory, so a missing list no longer costs the open a round trip.
 * Asks made together are merged per relay by the engine's planner.
 */
private const val TAG = "EngineThread"

/** At most this many notes of one thread are asked of the engine (root, the opened note, its nearest parents). */
internal const val ENGINE_THREAD_IDS = 4

/**
 * The thread's notes and the asked notes themselves, every one id- and
 * signature-checked by the engine; null when the engine couldn't answer.
 * [onRawEvent] gets each event's exact JSON (broadcast needs it).
 */
internal suspend fun NostrService.threadFromEngine(
    ids: List<String>,
    author: String?,
    onRawEvent: ((String, String) -> Unit)?,
): List<FeedNote>? = coroutineScope {
    val started = System.currentTimeMillis()
    val asked = ids.filter { it.length == 64 }.distinct().take(ENGINE_THREAD_IDS)
    if (asked.isEmpty()) return@coroutineScope emptyList()
    // The author is the root's; for the others the hint is enough.
    val answers = asked.mapIndexed { i, id ->
        async { EngineLoads.loadThread(id, if (i == 0) author else null, null) }
    }.awaitAll()
    if (answers.all { it == null }) return@coroutineScope null
    val notes = LinkedHashMap<String, FeedNote>()
    for (ev in answers.filterNotNull().flatMap { it.events }) {
        val note = ev.toFeedNote() ?: continue
        if (notes.putIfAbsent(note.id, note) == null) onRawEvent?.invoke(note.id, ev.toString())
    }
    Log.i(TAG, "thread ${asked.first().take(8)}: ${notes.size} events from ${answers.sumOf { it?.relays ?: 0 }} relay asks in ${System.currentTimeMillis() - started} ms")
    notes.values.sortedBy { it.createdAt }
}

internal fun JsonObject.toFeedNote(): FeedNote? {
    val id = this["id"]?.jsonPrimitive?.contentOrNull ?: return null
    val pk = this["pubkey"]?.jsonPrimitive?.contentOrNull ?: return null
    val kind = this["kind"]?.jsonPrimitive?.intOrNull ?: return null
    val content = this["content"]?.jsonPrimitive?.contentOrNull ?: ""
    val createdAt = this["created_at"]?.jsonPrimitive?.longOrNull ?: 0L
    val tags = runCatching { this["tags"]?.jsonArray?.map { t -> t.jsonArray.map { it.jsonPrimitive.content } } }.getOrNull().orEmpty()
    return FeedNote.fromEvent(id, pk, content, tags, createdAt, kind)
}
