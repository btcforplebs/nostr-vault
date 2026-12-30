package com.nostrvault.data.model

import java.util.Date

/** One note placed in a thread, carrying how deep it sits under the root. */
data class FeedThreadEntry(
    val note: FeedNote,
    /**
     * 0 for the root, 1 for a direct reply, and so on. Capped by
     * [FeedThreadGrouping.MAX_DEPTH] so a long argument cannot indent the
     * content off a phone screen.
     */
    val depth: Int,
) {
    val id: String get() = note.id
}

/**
 * A root note plus every reply to it present in the feed, flattened into
 * reading order.
 */
data class FeedThread(
    /** The thread root's event ID, present whether or not the root itself loaded. */
    val rootId: String,
    /**
     * The root note, or null when the feed only carries replies to it and the
     * root has not been fetched yet.
     */
    val root: FeedNote?,
    /** Root first (when present), then replies depth-first, oldest sibling first. */
    val entries: List<FeedThreadEntry>,
    /**
     * Newest `createdAt` anywhere in the thread — what the feed sorts on, so a
     * thread rises when someone replies rather than staying pinned to the
     * root's age.
     */
    val latestActivity: Date,
) {
    val id: String get() = rootId

    /** Everything below the root, in the same order as [entries]. */
    val replies: List<FeedThreadEntry>
        get() = if (root == null) entries else entries.filter { it.note.id != root.id }

    /**
     * The open note to keep once the card folds back to [limit] replies: null
     * when the fold hides [openId], so the reply doesn't come back open on the
     * next expand (iOS #3863). A note of another thread is kept.
     */
    fun openAfterFold(openId: String?, limit: Int): String? {
        if (openId == null || replies.size <= limit) return openId
        val shown = latestReplies(limit).mapTo(HashSet()) { it.id }
        return if (replies.any { it.id == openId } && openId !in shown) null else openId
    }

    /**
     * The [limit] most recent replies, plus each one's parent chain up to the
     * root, kept in reading order. A reply is what lifts a thread to the top
     * of the feed, so a folded card has to show the replies that did it rather
     * than the oldest few, and a reply shown without the note it answers reads
     * as if it answered the root. [keeping] stay too, whatever their age, with
     * their own parents.
     */
    fun latestReplies(limit: Int, keeping: Set<String> = emptySet()): List<FeedThreadEntry> {
        val all = replies
        if (all.size <= limit) return all
        val newest = all.withIndex()
            .sortedWith(compareByDescending<IndexedValue<FeedThreadEntry>> { it.value.note.createdAt }.thenByDescending { it.index })
            .take(limit)
            .map { it.value.id }
        val byId = all.associateBy { it.id }
        val shown = HashSet<String>()
        for (id in newest + keeping) {
            var current = byId[id]
            var hops = 0
            while (current != null && shown.add(current.id) && hops < 64) {
                current = current.note.parentEventId?.let { byId[it] }
                hops++
            }
        }
        return all.filter { it.id in shown }
    }

    /**
     * Notes some reply here answers that are not in the thread (and are not
     * its root): the card fetches them the way it fetches a missing root, so
     * the reply moves under its parent once that loads.
     */
    val missingParentIds: List<String>
        get() {
            val present = entries.mapTo(HashSet()) { it.id }
            return entries.mapNotNull { it.note.parentEventId }
                .filter { it != rootId && it !in present }
                .distinct()
        }
}

/** Mirrors iOS `FeedThreadGrouping.swift`: pure logic, no service/view dependency. */
object FeedThreadGrouping {
    /**
     * Indentation stops here; deeper replies keep their order but share the
     * last rail, which is what every readable mobile thread does.
     */
    const val MAX_DEPTH = 4

    private const val MAX_HOPS = 64

    /**
     * Arrange a flat, newest-first feed into threads.
     *
     * @param notes the feed as rendered today, in feed order.
     * @param resolveNote looks up a note that is referenced but not in
     *   [notes] (an ancestor the feed never showed). Returning null is fine —
     *   the thread is then rooted at the highest ancestor that did load.
     * @param keepFeedOrder keep threads in the order their roots first appear
     *   in [notes] instead of by latest activity. Popular is ranked by score
     *   and Global by time, and a reply fetched after the posts must not
     *   reshuffle either list.
     * @return threads ordered by `latestActivity`, newest first, unless
     *   [keepFeedOrder] is set.
     */
    /**
     * Drops conversations started by a blocked author (iOS #211) or by a
     * post the mute list [hides] outright (a muted hashtag or thread; a muted
     * word folds the thread into one row instead, [MutedThreadFold]). Their root is withheld from [build], so without this
     * the card would sit on "Loading the start of this thread..." forever.
     * iOS FeedThreadGrouping.groupFeed.
     */
    fun withoutBlocked(
        threads: List<FeedThread>,
        blocked: Set<String>,
        hides: (FeedNote) -> Boolean = { false },
        findNote: (String) -> FeedNote?,
    ): List<FeedThread> = threads.filter { thread ->
        if (thread.root != null) return@filter true
        val root = findNote(thread.rootId) ?: return@filter true
        root.pubkey !in blocked && !hides(root)
    }

    fun build(
        notes: List<FeedNote>,
        keepFeedOrder: Boolean = false,
        memo: FeedThreadMemo? = null,
        resolveNote: (String) -> FeedNote? = { null },
    ): List<FeedThread> {
        if (notes.isEmpty()) { memo?.clear(); return emptyList() }

        // Everything we can see: the feed plus any ancestor we can resolve.
        val pool = LinkedHashMap<String, FeedNote>()
        for (note in notes) pool[note.id] = note

        for (note in notes) {
            var currentId = note.parentEventId
            var hops = 0
            while (currentId != null && pool[currentId] == null && hops < MAX_HOPS) {
                val resolved = resolveNote(currentId) ?: break
                pool[currentId] = resolved
                currentId = resolved.parentEventId
                hops++
            }
        }

        // Resolve each feed note to the topmost ancestor we actually have.
        val rootIdCache = HashMap<String, String>()
        fun rootIdFor(note: FeedNote): String {
            rootIdCache[note.id]?.let { return it }

            val chain = mutableListOf<String>()
            var current = note
            var hops = 0
            while (true) {
                val parentId = current.parentEventId ?: break
                if (hops >= MAX_HOPS) break
                chain.add(current.id)
                val parent = pool[parentId]
                if (parent == null) {
                    // The parent never loaded. NIP-10 may still name the real
                    // root, which keeps sibling branches of one conversation
                    // together instead of scattering them.
                    val resolved = taggedRootId(current) ?: parentId
                    for (id in chain) rootIdCache[id] = resolved
                    rootIdCache[note.id] = resolved
                    return resolved
                }
                current = parent
                hops++
            }

            val resolved = current.id
            for (id in chain) rootIdCache[id] = resolved
            rootIdCache[note.id] = resolved
            return resolved
        }

        // Group, preserving the order roots first appear in the feed so a
        // stable tie-break exists for threads sharing a timestamp.
        val order = mutableListOf<String>()
        val grouped = HashMap<String, MutableList<FeedNote>>()
        val seenInGroup = HashMap<String, MutableSet<String>>()

        fun add(note: FeedNote, root: String) {
            if (seenInGroup[root]?.contains(note.id) == true) return
            val bucket = grouped.getOrPut(root) {
                seenInGroup[root] = mutableSetOf()
                order.add(root)
                mutableListOf()
            }
            bucket.add(note)
            seenInGroup[root]?.add(note.id)
        }

        for (note in notes) {
            val root = rootIdFor(note)
            add(note, root)

            // Pull in resolved ancestors between this note and the root so the
            // thread reads as a chain rather than jumping over missing links.
            var currentId = note.parentEventId
            var hops = 0
            while (currentId != null && hops < MAX_HOPS) {
                val ancestor = pool[currentId] ?: break
                add(ancestor, root)
                currentId = ancestor.parentEventId
                hops++
            }

            // A root taken from the NIP-10 tag (the reply's parent never
            // loaded) is no ancestor of anything in the pool, so the walk above
            // never adds it, and the card kept saying "Loading the start of
            // this thread…" with the root already fetched.
            if (pool[root] == null) resolveNote(root)?.let { pool[root] = it }
            pool[root]?.let { add(it, root) }
        }

        // A thread whose members are the same notes as last build is reused
        // whole (FeedThreadMemo); only the touched ones are laid out again.
        val built = order.mapNotNull { root ->
            val members = grouped[root] ?: return@mapNotNull null
            members to (memo?.reuse(root, members) ?: thread(root, members))
        }
        memo?.keep(built)
        val threads = built.map { it.second }

        if (keepFeedOrder) return threads
        val firstSeen = HashMap<String, Int>(order.size * 2)
        order.forEachIndexed { i, root -> firstSeen[root] = i }
        return threads.sortedWith(
            compareByDescending<FeedThread> { it.latestActivity }
                .thenBy { firstSeen[it.rootId] ?: -1 }
        )
    }

    private fun thread(root: String, members: List<FeedNote>): FeedThread {
        val rootNote = members.firstOrNull { it.id == root }
        val entries = flatten(members, root)
        val latest = members.maxOfOrNull { it.createdAt } ?: Date(0)
        return FeedThread(rootId = root, root = rootNote, entries = entries, latestActivity = latest)
    }

    /**
     * Depth-first walk from the root, oldest sibling first, so a thread reads
     * top to bottom the way it was written.
     */
    private fun flatten(members: List<FeedNote>, rootId: String): List<FeedThreadEntry> {
        val byId = members.associateBy { it.id }

        val children = HashMap<String, MutableList<FeedNote>>()
        val tops = mutableListOf<FeedNote>()
        for (note in members) {
            if (note.id == rootId) continue
            // A note whose parent is missing from this group still belongs to
            // the thread; hang it off the root rather than dropping it.
            val parentId = note.parentEventId
            if (parentId != null && byId[parentId] != null && parentId != note.id) {
                children.getOrPut(parentId) { mutableListOf() }.add(note)
            } else {
                tops.add(note)
            }
        }
        // A reply whose parent is missing sits among the root's own replies
        // by time, not after the root's whole reply tree: drawn last, a new
        // reply to a missing parent read as the newest answer to the root.
        if (byId[rootId] != null && tops.isNotEmpty()) {
            children.getOrPut(rootId) { mutableListOf() }.addAll(tops)
            tops.clear()
        }
        for (key in children.keys) {
            children[key]?.sortBy { it.createdAt }
        }
        tops.sortBy { it.createdAt }

        val entries = mutableListOf<FeedThreadEntry>()
        val visited = mutableSetOf<String>()

        fun visit(note: FeedNote, depth: Int) {
            if (!visited.add(note.id)) return
            entries.add(FeedThreadEntry(note = note, depth = minOf(depth, MAX_DEPTH)))
            for (child in children[note.id] ?: emptyList()) {
                visit(child, depth + 1)
            }
        }

        val root = byId[rootId]
        if (root != null) {
            visit(root, 0)
        } else {
            // Root never loaded: its direct replies become the top level.
            for (top in tops) visit(top, 1)
        }

        return entries
    }

    /**
     * The replies under one note, as condensed lines in reading order: each
     * reply followed by its own replies, oldest first at every level. Depth
     * starts at 1 for a direct reply and is capped at [MAX_DEPTH]. A note seen
     * twice (a reply cycle, or a duplicate in the pool) is drawn once. The
     * thread view's condensed mode. iOS: `FeedThreadGrouping.replyTree`.
     */
    fun replyTree(parentId: String, pool: List<FeedNote>): List<FeedThreadEntry> {
        val children = HashMap<String, MutableList<FeedNote>>()
        for (note in pool) {
            note.parentEventId?.let { children.getOrPut(it) { mutableListOf() }.add(note) }
        }
        val out = mutableListOf<FeedThreadEntry>()
        val seen = mutableSetOf(parentId)
        fun visit(id: String, depth: Int) {
            for (child in children[id].orEmpty().sortedBy { it.createdAt }) {
                if (!seen.add(child.id)) continue
                out.add(FeedThreadEntry(note = child, depth = minOf(depth, MAX_DEPTH)))
                visit(child.id, depth + 1)
            }
        }
        visit(parentId, 1)
        return out
    }

    /** The `root`-marked e-tag from NIP-10, when the author wrote one. */
    private fun taggedRootId(note: FeedNote): String? =
        note.tags.firstOrNull { it.size >= 4 && it[0] == "e" && it[3] == "root" }?.get(1)
}

/**
 * Which replies a thread view shows. Pure, so the rules are pinned by unit
 * tests. iOS: `ThreadReplyVisibility` (#1085).
 */
object ThreadReplyVisibility {

    /** Every note under [rootId], at any depth, among [notes]. Cycle-safe. */
    fun <T> descendants(rootId: String, notes: List<T>, id: (T) -> String, parentId: (T) -> String?): List<T> {
        val children = HashMap<String, MutableList<T>>()
        for (n in notes) parentId(n)?.let { children.getOrPut(it) { mutableListOf() }.add(n) }
        val result = mutableListOf<T>()
        val queue = ArrayDeque(listOf(rootId))
        val seen = mutableSetOf(rootId)
        while (queue.isNotEmpty()) {
            val next = queue.removeLast()
            for (child in children[next].orEmpty()) {
                if (!seen.add(id(child))) continue
                result.add(child)
                queue.addLast(id(child))
            }
        }
        return result
    }

    /**
     * Every reply under [targetId] in [pool], at any depth, except the ones
     * [hidden] drops (blocked people, spam). Everyone else shows, whoever
     * they are: replies from outside your network used to be folded behind
     * a button, and the thread then read as the author talking to
     * themselves, with the author's own answers to a folded reply gone with
     * it (Logen, 2026-10-22).
     */
    fun shown(targetId: String, pool: List<FeedNote>, hidden: (FeedNote) -> Boolean): List<FeedNote> =
        descendants(targetId, pool, { it.id }, { it.parentEventId }).filterNot(hidden)
}
