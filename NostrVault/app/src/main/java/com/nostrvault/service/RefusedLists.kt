package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.ContactManager.ListCopy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Follow lists signed here that every relay the account names refused, each with the real list it was built on. One
 * kept as "the list we know" is newer than the real one, so the next follow was built on it and published it (Tron,
 * #4130). The vault, another Write relay or a desktop Vault can still hold one (Tron, #4135), so every list found is
 * checked here before it counts. A relay the account names can take one later all the same: its answer was lost, or the
 * vault sent the list again. Seen there, it is refused no more ([taken]). Kept in [folder], a file per account, for after a relaunch.
 */
internal class RefusedLists(private val folder: () -> File? = { null }) {
    /**
     * One refused list, by its [idOf]. [builtOn]: the list as it was built on, refused too or not, as that one can turn
     * out taken; null when it is no longer kept ([trimmed]). [people]: who it named ([peopleOf]).
     */
    private class Refusal(val at: Long, val people: String, val builtOn: ListCopy?, val builtOnId: String?)

    /** By [idOf], oldest first. */
    private val accounts = HashMap<String, LinkedHashMap<String, Refusal>>()

    private fun of(owner: String) = accounts.getOrPut(owner) { read(owner) }

    @Synchronized
    fun refused(list: ListCopy, base: ListCopy) {
        val refusals = of(list.owner)
        val id = idOf(list)
        refusals.remove(id)
        refusals[id] = Refusal(list.createdAt, peopleOf(ContactManager.parseContactList(list.tags).pubkeys), base, idOf(base))
        trimmed(refusals)
        save(list.owner, refusals)
    }

    /**
     * Only the last [KEPT] keep every list they go back through. An older one keeps its place, so it never counts as
     * real again, and goes back to a list those still have, or to none known ([lost]).
     */
    private fun trimmed(refusals: LinkedHashMap<String, Refusal>) {
        val older = refusals.keys.take((refusals.size - KEPT).coerceAtLeast(0))
        if (older.isEmpty()) return
        val kept = HashMap<String, ListCopy>()
        for (id in refusals.keys.drop(older.size)) {
            var on = refusals[id]
            while (on?.builtOn != null && kept.put(on.builtOnId!!, on.builtOn!!) == null) on = refusals[on.builtOnId]
        }
        for (id in older) {
            val now = refusals.getValue(id)
            if (now.builtOnId == null || now.builtOnId in kept || now.builtOn?.createdAt == 0L) continue
            val real = under(refusals, id).takeIf { it.id in kept || it.list?.createdAt == 0L }
            refusals[id] = Refusal(now.at, now.people, real?.list, real?.id)
        }
    }

    /** One of the account's own relays has [list] after all: it counts again, and is what later ones go back to. */
    @Synchronized
    fun taken(list: ListCopy) {
        val refusals = of(list.owner)
        if (refusals.isNotEmpty() && refusals.remove(idOf(list)) != null) save(list.owner, refusals)
    }

    /** [taken] for each list [own], the relays the account names, sent. Another Write relay or a desktop Vault doesn't count. */
    fun taken(lookup: NostrService.ReplaceableLookup, own: Collection<String>) {
        val mine = own.map(ListMerge::key).toSet()
        for ((relay, event) in lookup.newestBy) if (ListMerge.key(relay) in mine) taken(event.asListCopy())
    }

    @Synchronized
    fun isRefused(list: ListCopy): Boolean = of(list.owner).let { it.isNotEmpty() && idOf(list) in it }

    /** [known], or the real list under it when it was refused; null when there was none, or none is known ([lost]). */
    @Synchronized
    fun settled(known: ListCopy?): ListCopy? {
        val refusals = of((known ?: return null).owner)
        if (refusals.isEmpty()) return known
        val id = idOf(known)
        return if (id in refusals) under(refusals, id).list?.takeIf { it.createdAt > 0 } else known
    }

    /** Whether [list] was refused and what it was built on isn't kept any more: a list was there, but not which. */
    @Synchronized
    fun lost(list: ListCopy): Boolean = isRefused(list) && under(of(list.owner), idOf(list)).list == null

    /**
     * The newest real list of [owner] refused ones were built on, so one this app had and no relay or vault may have any
     * more. Not one dated too far ahead, which would win over every later list.
     */
    @Synchronized
    fun lastReal(owner: String): ListCopy? {
        val refusals = of(owner)
        return refusals.values.filter { it.builtOnId !in refusals }.mapNotNull { it.builtOn }
            .filter { it.createdAt > 0 && ListMerge.notAhead(it.createdAt) }.maxByOrNull { it.createdAt }
    }

    private class Under(val list: ListCopy?, val id: String?)

    /** The first list down from the refused [id] that isn't refused. */
    private fun under(refusals: Map<String, Refusal>, id: String): Under {
        var on = refusals.getValue(id)
        val seen = hashSetOf(id)
        while (true) {
            val next = on.builtOnId ?: return Under(null, null)
            // Never round in a circle: a list is built on an older one, but the file could say anything.
            if (!seen.add(next)) return Under(null, null)
            on = refusals[next] ?: return Under(on.builtOn, next)
        }
    }

    /** Whether a refused list of [owner] names exactly [people]; dated [at], when given. */
    @Synchronized
    fun names(owner: String, people: Collection<String>, at: Long? = null): Boolean {
        val refusals = of(owner)
        if (refusals.isEmpty()) return false
        val id = peopleOf(people)
        return refusals.values.any { (at == null || it.at == at) && it.people == id }
    }

    /**
     * [lookup] without the refused lists: the newest copy a relay sent that isn't one. Another device may have
     * published a list since the one under the refused, on a relay that never saw the refused one.
     */
    fun real(lookup: NostrService.ReplaceableLookup): NostrService.ReplaceableLookup {
        if (lookup.event == null || !isRefused(lookup.event.asListCopy())) return lookup
        val sent = lookup.newestBy.filterValues { !isRefused(it.asListCopy()) }
        val newest = sent.values.maxByOrNull { it.createdAt }
        return lookup.copy(event = newest, from = sent.filterValues { it.id == newest?.id }.keys)
    }

    /**
     * What a list by [owner] built on one from [base] must be dated: after the refused ones too, or a relay holding one
     * would keep it. Not after one dated too far ahead (the phone's clock was wrong): relays would refuse this one too.
     * After [lastReal] as well, which would win over this one otherwise.
     */
    @Synchronized
    fun notBefore(owner: String, base: Long): Long =
        maxOf(base, of(owner).values.map { it.at }.filter { ListMerge.notAhead(it) }.maxOrNull() ?: 0L, lastReal(owner)?.createdAt ?: 0L) + 1

    /** The date of the newest list saved for [owner], [at], or of the real one under it when that was refused. */
    @Synchronized
    fun settledDate(owner: String, at: Long): Long = of(owner).let { refusals ->
        val id = refusals.entries.firstOrNull { it.value.at == at }?.key ?: return at
        under(refusals, id).list?.createdAt ?: 0L
    }

    /** On disk each list once: several refused in a row share the one under them. */
    @Serializable
    private class Saved(val lists: List<SavedList> = emptyList(), val refused: List<SavedRefusal> = emptyList())

    @Serializable
    private class SavedList(val createdAt: Long, val tags: List<List<String>>, val content: String)

    /** [builtOn]: the place in [Saved.lists], null when that list isn't kept. */
    @Serializable
    private class SavedRefusal(val id: String, val createdAt: Long, val people: String, val builtOn: Int? = null)

    private fun file(owner: String): File? = folder()?.let { File(it, "refused_follow_lists_$owner.json") }

    private fun read(owner: String): LinkedHashMap<String, Refusal> {
        val found = LinkedHashMap<String, Refusal>()
        if (owner.isEmpty()) return found
        runCatching {
            // What another one of these saved just before counts.
            CompletableFuture.runAsync({}, writer).join()
            val file = file(owner)?.takeIf { it.exists() } ?: return found
            val saved = json.decodeFromString(Saved.serializer(), file.readText())
            val lists = saved.lists.map { ListCopy(owner, it.tags, it.content, it.createdAt) }.map { it to idOf(it) }
            for (one in saved.refused) {
                val (list, id) = one.builtOn?.let(lists::getOrNull) ?: (null to null)
                found[one.id] = Refusal(one.createdAt, one.people, list, id)
            }
        }.onFailure { Log.w(TAG, "refused follow lists not read: ${it.message}") }
        return found
    }

    /** Known here at once, on disk a moment later: written on [writer], so the caller (often the main thread) never waits. */
    private fun save(owner: String, now: Map<String, Refusal>) {
        val refusals = LinkedHashMap(now)
        writer.execute { write(owner, refusals) }
    }

    private fun write(owner: String, refusals: Map<String, Refusal>) {
        runCatching {
            val file = file(owner) ?: return
            val lists = LinkedHashMap<String, ListCopy>()
            for (one in refusals.values) if (one.builtOn != null) lists[one.builtOnId!!] = one.builtOn
            val place = lists.keys.withIndex().associate { (i, id) -> id to i }
            val saved = Saved(
                lists.values.map { SavedList(it.createdAt, it.tags, it.content) },
                refusals.map { (id, one) -> SavedRefusal(id, one.at, one.people, one.builtOnId?.let(place::get)) },
            )
            WholeFile.write(file, json.encodeToString(Saved.serializer(), saved))
        }.onFailure { Log.e(TAG, "refused follow lists not saved: ${it.message}") }
    }

    internal companion object {
        private const val TAG = "RefusedLists"

        /** One thread for every save, so they land in the order they were made. */
        val writer: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "refused-follow-lists").apply { isDaemon = true } }

        /** Refusals kept with the lists they go back to, per account; the older ones by id. */
        private const val KEPT = 20
        private val json = Json { ignoreUnknownKeys = true }

        /** What tells one list from another here. Not the event's own id: a list built here has none yet. */
        private fun idOf(list: ListCopy): String = hash { put ->
            put("${list.createdAt}")
            put(list.content)
            for (tag in list.tags) {
                put("${tag.size}")
                tag.forEach(put)
            }
        }

        private fun peopleOf(people: Collection<String>): String = hash { put -> people.toSortedSet().forEach(put) }

        private fun hash(parts: (put: (String) -> Unit) -> Unit): String {
            val sha = MessageDigest.getInstance("SHA-256")
            parts { part ->
                val bytes = part.toByteArray()
                sha.update("${bytes.size}:".toByteArray())
                sha.update(bytes)
            }
            return sha.digest().joinToString("") { "%02x".format(it) }
        }
    }
}

/**
 * What the screen goes back to once every relay [refused] a list: the last one that wasn't, which [rollback] (the
 * screen before) isn't when that showed another refused edit, or when the newest list had someone the screen didn't.
 * Null leaves the screen alone: it shows neither the edit as tapped ([shown]) nor the refused list, so a newer edit
 * owns it; or the edit is never rolled back.
 */
internal fun FeedService.lastRealFollows(refused: ListCopy, shown: List<String>, rollback: List<String>?): List<String>? {
    val now = _followedPubkeys.value
    if (rollback == null || nostrService.activeHexPubkey != refused.owner) return null
    if (now != shown && now != contactManager.parseContactList(refused.tags).pubkeys) return null
    val real = refusedLists.settled(refused) ?: return rollback
    return KeptFollow.withPending(contactManager.parseContactList(real.tags).pubkeys, keptFollowsPending, refused.owner)
}

/** [followRollback] for an edit never signed; the last real list instead when that shows an edit refused meanwhile. */
internal fun FeedService.unsignedRollback(shown: List<String>, rollback: List<String>?, owner: String): List<String>? {
    val back = followRollback(_followedPubkeys.value, shown, rollback) ?: return null
    val real = knownContactList?.takeIf { it.owner == owner }?.let { contactManager.parseContactList(it.tags).pubkeys } ?: return back
    return if (real.toSet() == back.toSet() || !refusedLists.names(owner, back)) back else KeptFollow.withPending(real, keptFollowsPending, owner)
}

/** A restored list every relay refused, shown by a reload that found it in the vault first: back to the last real one. */
internal suspend fun FeedService.showAfterRefusedRestore(refused: ListCopy, before: List<String>) = withContext(Dispatchers.Main.immediate) {
    lastRealFollows(refused, contactManager.parseContactList(refused.tags).pubkeys, before)?.let {
        _followedPubkeys.value = it
        recomputeFilteredNotes()
        resubscribePrimaryToConnected()
    }
}

internal fun NostrEvent.asListCopy() = ListCopy(pubkey, tags, content, createdAt)

/** Every relay refused [list], built on [base]: what the app builds the next one on is the last real list again. */
internal fun FeedService.listRefused(list: ListCopy, base: ListCopy) {
    refusedLists.refused(list, base)
    knownContactList = refusedLists.settled(knownContactList)
}
