package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupList10009
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.PrivateListPart
import com.nostrvault.service.ListMerge
import com.nostrvault.service.decryptOwnList
import com.nostrvault.service.encryptOwnList
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Groups rebuild D4: joins and leaves made here are written into the
 * account's kind 10009, so other clients and the account's other devices see
 * them (Logen Q1 = yes). Apple twin: Services/Groups/GroupService+List.swift.
 *
 * Each write first reads the newest list from the account's relays
 * ([ListMerge.editBase]) and writes nothing when they don't answer, so it
 * never replaces a list it hasn't seen (Tron, #2940). It then adds or removes
 * one `group` tag per change on that list's own tags, keeping everything else
 * (other clients' entries, `r` tags, the content) exactly as it was.
 */
internal class GroupList(private val g: GroupService) {
    /** What the newest list is, read fresh from the account's relays. */
    sealed class Base {
        data class Found(val event: GroupWireEvent) : Base()
        object None : Base()
        data class Unknown(val why: String?) : Base()
    }

    // Seams for tests.
    internal var lookup: suspend (String) -> Base = { me -> lookupWithNostr(me) }
    internal var signer: suspend (List<List<String>>, String, Long) -> GroupWireEvent? = { tags, content, notBefore ->
        signWithNostr(tags, content, notBefore)
    }
    internal var post: (GroupWireEvent) -> Unit = { event -> postWithNostr(event) }
    /** Opens the list's encrypted content (account, content) to its JSON text; null when this device can't. */
    internal var openPrivate: suspend (String, String) -> String? = { me, content -> openWithNostr(me, content) }
    /** Encrypts the private half's JSON text to the account itself; null when this device can't. */
    internal var sealPrivate: suspend (String, String) -> String? = { me, text -> sealWithNostr(me, text) }
    /**
     * Whether a group is private or closed, so its entry stays out of the public tags. Null until its details (39000)
     * are in: a join of it waits, since a public tag would show a private group's name to everyone.
     */
    internal var secret: (GroupRef) -> Boolean? = { ref ->
        if (ref in createdClosed) true else g._states.value[ref]?.info?.let { it.isPrivate || it.isClosed }
    }
    /** Groups made invite-only here: the relay's first 39000 for one comes before the edit that closes it. */
    internal val createdClosed: MutableSet<GroupRef> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    private fun isSecret(ref: GroupRef) = secret(ref) == true
    private fun readyJoins(store: GroupListStore) = store.joins(g.allowLoopback).filter { secret(it.ref) != null }

    /** One write at a time, so two changes can't each edit the same old list. */
    private val mutex = Mutex()

    /** Why the last write didn't happen (the list wasn't known), for the log and tests; null after a write. */
    @Volatile internal var lastRefusal: String? = null
        private set

    /**
     * Writes this device's pending joins and leaves. A failed read or sign
     * keeps them (the rows still show) and the next list read tries again.
     */
    fun write() {
        if (!g.sending.canSign) return
        val store = g.store()
        if (readyJoins(store).isEmpty() && store.leaves(g.allowLoopback).isEmpty()) {
            val published = g.publishedList
            if (!GroupList10009.listsSecretPublicly(published?.tags.orEmpty(), ::isSecret)) return
            // Only the move of a closed or private group to the encrypted half: once per published list and account.
            // Every metadata EOSE calls this, and each try can be an Amber or bunker prompt (decrypt, encrypt, sign), so a
            // refusal used to come back on every group open and reconnect.
            val key = "${g.account}:${published?.id}"
            if (movedFor == key) return
            movedFor = key
        }
        g.scope.launch { writeNow() }
    }

    /** [ref]'s details came in: writes the list when a join of it waited for them, or when they show it belongs in the encrypted half. */
    fun detailsSeen(ref: GroupRef) {
        val moves = isSecret(ref) && g.publishedList?.tags.orEmpty().any { GroupList10009.names(it, ref) }
        if (moves || g.store().joins(g.allowLoopback).any { it.ref == ref }) write()
    }

    /** The account and published list the secret-group move was last tried for, this session. */
    @Volatile private var movedFor: String? = null

    internal suspend fun writeNow(): Boolean = mutex.withLock {
        val me = g.account
        val gen = g.generation
        if (me.isEmpty()) return@withLock false
        // Taken inside the lock: a write that waited sees what the one before it did.
        val store = g.store()
        val joins = readyJoins(store)
        val leaves = store.leaves(g.allowLoopback)
        if (joins.isEmpty() && leaves.isEmpty() &&
            !GroupList10009.listsSecretPublicly(g.publishedList?.tags.orEmpty(), ::isSecret)
        ) return@withLock false

        val read = runCatching { lookup(me) }.onFailure { if (it is CancellationException) throw it }
            .getOrElse { Base.Unknown(ListMerge.NOT_ANSWERED) }
        if (gen != g.generation) return@withLock false
        // The list read now, or the one this session already wrote if relays still serve an older copy.
        val base: GroupWireEvent? = when (read) {
            is Base.Unknown -> {
                lastRefusal = read.why ?: ListMerge.NOT_ANSWERED
                GroupService.log("10009 not written: ${lastRefusal}")
                return@withLock false
            }
            is Base.Found -> GroupList10009.newest(listOfNotNull(read.event, g.publishedList), me)
            Base.None -> g.publishedList
        }
        // Null: the private half can't be read. It goes back as it is, and only the public tags change.
        val privateTags = privateTags(me, base?.content.orEmpty())
        if (gen != g.generation) return@withLock false
        val halves = GroupList10009.edited(base?.tags.orEmpty(), privateTags.orEmpty(), joins, leaves, move = privateTags != null, ::isSecret)
        val tags = halves.tags
        if (base != null && privateTags == null && tags == base.tags) {
            lastRefusal = PRIVATE_UNREADABLE
            GroupService.log("10009 not written: $lastRefusal")
            return@withLock false
        }
        if (base != null && tags == base.tags && halves.privateTags == privateTags) {
            written(base, privateTags)
            return@withLock true
        }
        val content = when {
            privateTags == null || halves.privateTags == privateTags -> base?.content.orEmpty()
            halves.privateTags.isEmpty() -> ""
            else -> PrivateListPart.sealed(
                privateJson(halves.privateTags), nip04 = false,
                decrypt = { text, _ -> openPrivate(me, text) }, encrypt = { text, _ -> sealPrivate(me, text) },
            ) ?: run {
                lastRefusal = PRIVATE_UNSEALED
                GroupService.log("10009 not written: $lastRefusal")
                return@withLock false
            }
        }
        if (gen != g.generation) return@withLock false
        val signed = try {
            signer(tags, content, (base?.createdAt ?: 0) + 1)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            GroupService.log("10009 not signed: ${e.message}")
            null
        }
        if (signed == null || gen != g.generation || signed.pubkey != me ||
            signed.kind != GroupKinds.SIMPLE_GROUPS_LIST || signed.tags != tags || signed.content != content
        ) return@withLock false
        post(signed)
        written(signed, halves.privateTags.takeIf { privateTags != null }, base?.tags.orEmpty())
        lastRefusal = null
        true
    }

    /**
     * Takes the list just written (or found already up to date) as the
     * published one: the joins and leaves it now has are done. With [privateTags]
     * null (not readable here) the private rows read before stay: the ones that
     * weren't in the public tags it replaced ([before]).
     */
    private suspend fun written(
        event: GroupWireEvent, privateTags: List<List<String>>?, before: List<List<String>> = emptyList(),
    ) = withContext(g.main) {
        if (GroupList10009.newest(listOfNotNull(event, g.publishedList), g.account) != event) return@withContext
        g.publishedList = event
        val held = if (privateTags != null) emptyList() else g.store().remote(g.allowLoopback)
            .filter { e -> before.none { GroupList10009.names(it, e.ref) } }
        val rows = GroupList10009.entries(event.tags + privateTags.orEmpty() + GroupList10009.tags(held), g.allowLoopback)
        val store = g.store().withRemote(rows, g.allowLoopback)
        g.save(store)
        g.apply(store.shown(g.allowLoopback))
    }

    /**
     * The `group` tags in a list's encrypted content: empty when it has none,
     * null when it has some this device can't open (or they aren't a list).
     */
    internal suspend fun privateTags(me: String, content: String): List<List<String>>? =
        PrivateListPart.open(content) { text, _ -> openPrivate(me, text) }

    /**
     * Every group [event] lists, public and private. When its private half
     * can't be opened here, the private rows last read are kept rather than
     * dropped (they are still in the list, just unreadable right now).
     */
    internal suspend fun entries(event: GroupWireEvent, previous: List<GroupList10009.Entry>): List<GroupList10009.Entry> {
        val public = GroupList10009.entries(event.tags, g.allowLoopback)
        val priv = privateTags(event.pubkey, event.content)
        if (priv != null) return GroupList10009.entries(event.tags + priv, g.allowLoopback)
        val shown = public.map { it.ref }.toSet()
        return public + previous.filter { it.ref !in shown }
    }

    // ── Nostr ────────────────────────────────────────────────────────────

    private suspend fun openWithNostr(me: String, content: String): String? {
        val ns = g.nostrService ?: return null
        return ns.decryptOwnList(me, content, nip04 = content.contains("?iv="))
    }

    private suspend fun sealWithNostr(me: String, text: String): String? {
        val ns = g.nostrService ?: return null
        return ns.encryptOwnList(me, text, nip04 = false)
    }

    private suspend fun lookupWithNostr(me: String): Base {
        val ns = g.nostrService ?: return Base.Unknown(null)
        val own = ns.ownListRelays(me)
        val lookup = runCatching {
            ns.lookupNewestReplaceable(GroupKinds.SIMPLE_GROUPS_LIST, me, (own + g.configStore.config.value.readRelays.take(3)).distinct())
        }.onFailure { if (it is CancellationException) throw it }
            .getOrElse { NostrService.ReplaceableLookup(null, 0, 0) }
        return when (val base = ListMerge.editBase(lookup, null, own)) {
            // Never edit a copy whose signature doesn't check out.
            is ListMerge.EditBase.Found ->
                if (g.verify(EventPublisher.serializeSignedEvent(base.event))) Base.Found(base.event.toWire()) else Base.Unknown(null)
            ListMerge.EditBase.None -> Base.None
            is ListMerge.EditBase.Unknown -> Base.Unknown(base.why)
        }
    }

    private suspend fun signWithNostr(tags: List<List<String>>, content: String, notBefore: Long): GroupWireEvent? {
        val ns = g.nostrService ?: return null
        val lock = ns.lockPostingAccount()
        if (lock.hex != g.account) return null
        val event = ns.signEventAsync(
            kind = GroupKinds.SIMPLE_GROUPS_LIST,
            content = content,
            tags = tags,
            lockedTo = lock,
            notBefore = notBefore,
        ) ?: return null
        ns.requireStillPostingAs(lock, event.pubkey)
        lastSigned = event
        return event.toWire()
    }

    /** The NostrEvent behind the last [signWithNostr], for [postWithNostr]. */
    private var lastSigned: NostrEvent? = null

    private fun postWithNostr(event: GroupWireEvent) {
        val signed = lastSigned?.takeIf { it.id == event.id } ?: return
        g.nostrService?.postEvent(signed)
    }

    private fun privateJson(tags: List<List<String>>): String =
        JsonArray(tags.map { t -> JsonArray(t.map { JsonPrimitive(it) }) }).toString()

    companion object {
        const val PRIVATE_UNREADABLE = "its private part couldn't be opened on this device"
        const val PRIVATE_UNSEALED = "its private part couldn't be encrypted on this device"
    }

    private fun NostrEvent.toWire(): GroupWireEvent =
        GroupWireEvent.of(id, pubkey, createdAt, kind, tags, content)
}
