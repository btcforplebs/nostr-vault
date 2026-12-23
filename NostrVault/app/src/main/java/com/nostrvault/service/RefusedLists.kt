package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.ContactManager.ListCopy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/**
 * Follow lists signed here that every relay the account names refused, each with the real list it was built on. One
 * kept as "the list we know" is newer than the real one, so the next follow was built on it and published it (Tron,
 * #4130). The vault, another Write relay or a desktop Vault can still hold one (Tron, #4135), so every list found is
 * checked here before it counts. Kept in [folder], a file per account, for after a relaunch.
 */
internal class RefusedLists(private val folder: () -> File? = { null }) {
    /** Never to another refused list: [refused] looks through those. Oldest first. */
    private val accounts = HashMap<String, LinkedHashMap<ListCopy, ListCopy>>()

    private fun of(owner: String) = accounts.getOrPut(owner) { read(owner) }

    @Synchronized
    fun refused(list: ListCopy, base: ListCopy) {
        val builtOn = of(list.owner)
        val real = builtOn[base] ?: base
        // Lists signed on top of [list] before its refusal came back go under it too.
        for ((later, under) in builtOn.toMap()) if (under == list) builtOn[later] = real
        builtOn[list] = real
        while (builtOn.size > KEPT) builtOn.remove(builtOn.keys.first())
        save(list.owner, builtOn)
    }

    @Synchronized
    fun isRefused(list: ListCopy): Boolean = list in of(list.owner)

    /** [known], or the real list under it when it was refused; null when there was none. */
    @Synchronized
    fun settled(known: ListCopy?): ListCopy? {
        val under = of((known ?: return null).owner)[known] ?: return known
        return under.takeIf { it.createdAt > 0 }
    }

    /** Whether a refused list of [owner] names exactly [people]; dated [at], when given. */
    @Synchronized
    fun names(owner: String, people: Collection<String>, at: Long? = null): Boolean = people.toSet().let { set ->
        of(owner).keys.any { (at == null || it.createdAt == at) && ContactManager.parseContactList(it.tags).pubkeys.toSet() == set }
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

    /** What a list by [owner] built on one from [base] must be dated: after the refused ones too, or a relay holding one would keep it. */
    @Synchronized
    fun notBefore(owner: String, base: Long): Long =
        maxOf(base, of(owner).keys.maxOfOrNull { it.createdAt } ?: 0L) + 1

    /** The date of the newest list saved for [owner], [at], or of the real one under it when that was refused. */
    @Synchronized
    fun settledDate(owner: String, at: Long): Long = of(owner).entries.firstOrNull { it.key.createdAt == at }?.value?.createdAt ?: at

    /** On disk each list once: several refused in a row share the one under them. */
    @Serializable
    private class Saved(val lists: List<SavedList> = emptyList(), val refused: List<Pair> = emptyList())

    @Serializable
    private class SavedList(val createdAt: Long, val tags: List<List<String>>, val content: String)

    /** Places in [Saved.lists]. */
    @Serializable
    private class Pair(val list: Int, val builtOn: Int)

    private fun file(owner: String): File? = folder()?.let { File(it, "refused_follow_lists_$owner.json") }

    private fun read(owner: String): LinkedHashMap<ListCopy, ListCopy> {
        val found = LinkedHashMap<ListCopy, ListCopy>()
        if (owner.isEmpty()) return found
        runCatching {
            val file = file(owner)?.takeIf { it.exists() } ?: return found
            val saved = json.decodeFromString(Saved.serializer(), file.readText())
            val lists = saved.lists.map { ListCopy(owner, it.tags, it.content, it.createdAt) }
            for (pair in saved.refused) found[lists[pair.list]] = lists[pair.builtOn]
        }.onFailure { Log.w(TAG, "refused follow lists not read: ${it.message}") }
        return found
    }

    private fun save(owner: String, builtOn: Map<ListCopy, ListCopy>) {
        runCatching {
            val file = file(owner) ?: return
            val lists = (builtOn.keys + builtOn.values).distinct()
            val saved = Saved(
                lists.map { SavedList(it.createdAt, it.tags, it.content) },
                builtOn.map { (list, base) -> Pair(lists.indexOf(list), lists.indexOf(base)) },
            )
            WholeFile.write(file, json.encodeToString(Saved.serializer(), saved))
        }.onFailure { Log.e(TAG, "refused follow lists not saved: ${it.message}") }
    }

    private companion object {
        const val TAG = "RefusedLists"

        /** Refused lists kept per account; a relay holds only the newest it took. */
        const val KEPT = 20
        val json = Json { ignoreUnknownKeys = true }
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
