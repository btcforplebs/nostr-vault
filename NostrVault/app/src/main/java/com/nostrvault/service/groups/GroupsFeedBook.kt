package com.nostrvault.service.groups

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MuteRules
import com.nostrvault.service.FeedFilterEngine
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/** What the Groups feed asks a relay for. */
internal object GroupsFeedAsk {
    const val PAGE = 100
    const val OLDER = 60
    const val MAX_POSTS = 600
    /** Kept on the device for the next open. */
    const val SAVED = 60

    /** NIP-71 videos: in Media only. */
    val VIDEOS = listOf(21, 22)
    private val PICTURES = listOf(20) + VIDEOS
    val KINDS = listOf(1, 6, 1068) + PICTURES

    val NEWEST = filter(KINDS, PAGE)
    /** Asked for on their own too, so a chatty relay still fills Media. */
    val NEWEST_PICTURES = filter(PICTURES, 40)

    fun older(before: Long): JsonObject = filter(KINDS, OLDER, until = maxOf(0, before - 1))

    fun ids(ids: List<String>): JsonObject = buildJsonObject { putJsonArray("ids") { ids.forEach { add(it) } } }

    private fun filter(kinds: List<Int>, limit: Int, until: Long? = null) = buildJsonObject {
        putJsonArray("kinds") { kinds.forEach { add(it) } }
        put("limit", limit)
        if (until != null) put("until", until)
    }
}

/**
 * One relay's posts for the Groups feed: checked, filtered and kept in order
 * here, off the main thread, so the screen only takes a finished list. Used on
 * [GroupsFeedReader]'s queue only. Apple twin: GroupsFeedBook.swift.
 */
internal class GroupsFeedBook(val address: String, private var gate: Gate, private val verify: (JsonObject) -> Boolean) {
    /** Who may show and who may not. */
    class Gate(
        /** Null is everyone. */
        val trust: Set<String>? = null,
        val blocked: Set<String> = emptySet(),
        val mutes: MuteRules = MuteRules.NONE,
        val me: String = "",
    )

    data class Shown(
        val notes: List<FeedNote> = emptyList(),
        val media: List<FeedNote> = emptyList(),
        /** There are posts, but your Web of Trust leaves out every one. */
        val onlyHidden: Boolean = false,
        /** The relay has these at all, whoever posted them. */
        val hasNotes: Boolean = false,
        val hasMedia: Boolean = false,
    )

    private enum class Verdict { SHOWN, UNTRUSTED, REFUSED }
    private class Post(val note: FeedNote, val json: JsonObject?, var verdict: Verdict) {
        val at: Long = note.createdAt.time / 1000
        val isVideo = note.kind in GroupsFeedAsk.VIDEOS
    }

    /** Newest first. */
    private val posts = ArrayList<Post>()
    private val seen = HashSet<String>()

    /**
     * Nothing is missing at or after this moment (seconds). Older posts can be
     * on hand (pictures are asked for apart), but wait for it in Notes: they
     * would hide a gap. Null: nothing was read yet.
     */
    var floor: Long? = null
        private set
    private var pageOldest: Long? = null
    private var newestBefore: Long? = null
    private var pageCount = 0
    /** Everything the relay keeps has been read. */
    var reachedEnd = false
        private set
    val isFull: Boolean get() = posts.size >= GroupsFeedAsk.MAX_POSTS

    fun regate(next: Gate) {
        gate = next
        for (post in posts) post.verdict = judge(post.note)
    }

    /** Before the newest page is asked for, on every connect. */
    fun beginNewest() {
        pageOldest = null
        pageCount = 0
        newestBefore = floor?.let { f -> posts.firstOrNull { it.at >= f }?.at }
    }

    fun beginOlder() {
        pageOldest = null
        pageCount = 0
    }

    /** An event of the page being read, whether it can show or not: how far back the page went. */
    fun paged(event: JsonObject) {
        val at = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return
        pageCount++
        pageOldest = minOf(at, pageOldest ?: at)
    }

    fun endNewest() {
        val oldest = pageOldest
        val old = floor
        val before = newestBefore
        when {
            oldest == null -> { floor = 0; reachedEnd = true }
            // It reaches what was here before, so that still stands.
            old != null && before != null && oldest <= before -> floor = minOf(old, oldest)
            else -> { floor = oldest; reachedEnd = false }
        }
    }

    fun endOlder() {
        val oldest = pageOldest
        if (oldest == null) { floor = 0; reachedEnd = true } else floor = minOf(oldest, floor ?: oldest)
    }

    /** Where the notes on hand stop being whole: the floor, or while the first page comes in, how far it got. */
    private val wholeFrom: Long get() = floor ?: pageOldest ?: Long.MAX_VALUE

    /** Takes one event in; the post when it is new, signed and one of ours. */
    fun add(event: JsonObject): FeedNote? {
        val id = event.text("id") ?: return null
        if (id in seen) return null
        val note = note(event) ?: return null
        insert(note, event)
        return note
    }

    fun insert(note: FeedNote, json: JsonObject?) {
        if (!seen.add(note.id)) return
        val post = Post(note, json, judge(note))
        var low = 0
        var high = posts.size
        while (low < high) {
            val mid = (low + high) / 2
            if (posts[mid].at >= post.at) low = mid + 1 else high = mid
        }
        posts.add(low, post)
        if (posts.size > GroupsFeedAsk.MAX_POSTS) {
            // What falls off is asked for again when you scroll there.
            val gone = posts.removeAt(posts.lastIndex)
            seen -= gone.note.id
            reachedEnd = false
            floor = floor?.let { maxOf(it, posts.last().at) }
        }
    }

    private fun note(event: JsonObject): FeedNote? = runCatching {
        val kind = (event["kind"] as? JsonPrimitive)?.intOrNull ?: return null
        val tags = tags(event)
        // A post in a group belongs to that group's chat, not to a feed whose posts can be reposted anywhere.
        if (kind !in GroupsFeedAsk.KINDS || isGroupContent(tags) || !verify(event)) return null
        val note = noteOf(event, kind, tags) ?: return null
        // A bare repost points at a post this relay may not have; one can carry a group's message too.
        if (note.isBareRepost || isGroupContent(note.tags)) return null
        if (note.mediaURLs.isEmpty() && (kind in GroupsFeedAsk.VIDEOS || FeedNote.isNoiseOrSpam(note.content, note.tags))) return null
        note
    }.getOrNull()

    private fun judge(note: FeedNote): Verdict = when {
        FeedFilterEngine.involvesBlocked(note, gate.blocked) || FeedFilterEngine.mutedFor(note, gate.mutes, setOf(gate.me)) -> Verdict.REFUSED
        // Judged on the signer, a repost's reposter, as Global does.
        gate.trust?.contains(note.repostedBy ?: note.pubkey) == false && (note.repostedBy ?: note.pubkey) != gate.me -> Verdict.UNTRUSTED
        else -> Verdict.SHOWN
    }

    fun shown(): Shown {
        val notes = ArrayList<FeedNote>()
        val media = ArrayList<FeedNote>()
        var hidden = 0
        var hasNotes = false
        var hasMedia = false
        for (post in posts) {
            if (post.verdict == Verdict.REFUSED) continue
            if (!post.isVideo) hasNotes = true
            val isMedia = post.note.mediaURLs.isNotEmpty()
            if (isMedia) hasMedia = true
            if (post.verdict == Verdict.UNTRUSTED) { hidden++; continue }
            if (!post.isVideo && post.at >= wholeFrom) notes += post.note
            if (isMedia) media += post.note
        }
        return Shown(notes, media, hidden > 0 && notes.isEmpty() && media.isEmpty(), hasNotes, hasMedia)
    }

    /** The newest posts, for the next open. */
    fun toSave(): GroupsFeedFiles.Posts? {
        val whole = floor ?: return null
        val kept = posts.filter { it.json != null && it.at >= whole }.take(GroupsFeedAsk.SAVED)
        val from = if (kept.size < GroupsFeedAsk.SAVED) whole else kept.last().at
        return GroupsFeedFiles.Posts(from, kept.mapNotNull { it.json })
    }

    /** The posts kept from last time, checked again like any other. */
    fun load(saved: GroupsFeedFiles.Posts): List<Pair<FeedNote, JsonObject>> {
        if (floor != null || saved.events.isEmpty()) return emptyList()
        return saved.events.mapNotNull { e -> add(e)?.let { it to e } }.also { floor = saved.floor }
    }

    companion object {
        fun isGroupContent(tags: List<List<String>>): Boolean = tags.any { it.size >= 2 && it[0] == "h" }

        /** Any signed event as a note, for a quoted post. */
        fun quoted(event: JsonObject, verify: (JsonObject) -> Boolean): FeedNote? = runCatching {
            val kind = (event["kind"] as? JsonPrimitive)?.intOrNull ?: return null
            if (verify(event)) noteOf(event, kind, tags(event)) else null
        }.getOrNull()

        private fun noteOf(event: JsonObject, kind: Int, tags: List<List<String>>): FeedNote? = FeedNote.fromEvent(
            id = event.text("id") ?: return null, pubkey = event.text("pubkey") ?: return null, content = event.text("content") ?: return null,
            tags = tags, createdAt = (event["created_at"] as? JsonPrimitive)?.longOrNull ?: return null, kind = kind,
        )

        private fun tags(event: JsonObject): List<List<String>> =
            (event["tags"] as? JsonArray).orEmpty().map { tag -> (tag as? JsonArray).orEmpty().map { (it as? JsonPrimitive)?.contentOrNull.orEmpty() } }

        private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
    }
}
