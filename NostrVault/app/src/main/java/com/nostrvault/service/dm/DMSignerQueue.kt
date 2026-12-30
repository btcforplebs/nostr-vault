package com.nostrvault.service

import com.nostrvault.service.DMService.Companion.SIGNER_ROOM
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/**
 * What a signer hasn't opened yet. Every message for a bunker account goes
 * through [DMService.pendingDecryptQueue], which is saved with the account, and
 * leaves it only once opened. A message the signer refused, or never answered,
 * used to be dropped without a word; now it waits there and Messages says so,
 * with Retry (the banner Amber accounts already had).
 *
 * One request at a time. A broken message, which any stranger can send, looks
 * exactly like a signer that says no. So after two refusals in a row, no
 * answer, or a refusal with nothing left to ask, the signer is asked to open a line of our own ([opensOurLine]):
 * - it does: those messages are asked for once more, as it may have been a
 *   moment's trouble, and the ones refused again are [broken]. They stay saved,
 *   out of everyone's way, with one line and "Try again" in Messages.
 * - it doesn't: the signer is away for that kind of message, and nothing is
 *   held against the messages. Only our line is tried now and then.
 */
internal class DMBunkerTries(
    private val fits: (JsonObject) -> Boolean = BunkerRequest::fits,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    /** Refused or unanswered, and how often. Asked for again only when in [again]. */
    private val refused = HashMap<String, Int>()
    private val again = HashSet<String>()
    /** Those of [again] refused by a signer that has opened our own line since. */
    private val sure = HashSet<String>()
    /** Refused again by a signer that opened our own line in between. */
    private val broken = HashSet<String>()
    /** Refused in a row, nothing of that kind opened between. */
    private val row = HashMap<Int, MutableSet<String>>()
    /** Is it the signer? By kind: it may allow one kind of message and not the other. */
    private val check = HashSet<Int>()
    private val away = HashSet<Int>()
    private var lastNoAt = 0L
    private var followUps = 0

    /** Whether the signer may still be asked for [event]: not broken, and not too big for a bunker. */
    @Synchronized fun isActive(event: JsonObject) = event.dmId() !in broken && fits(event)

    /**
     * The next message worth asking for, or null when all that is left has to
     * wait. Newest first: one that just came doesn't wait behind years of old ones.
     */
    @Synchronized fun next(queue: Collection<JsonObject>): JsonObject? = queue.filter {
        val id = it.dmId()
        it.dmKind() !in away && it.dmKind() !in check && (id !in refused || id in again) && isActive(it)
    }.maxByOrNull { it["created_at"]?.jsonPrimitive?.longOrNull ?: 0L }

    /** The kind of message our own line has to be tried for before going on, if any; [checked] takes the answer. */
    @Synchronized fun toCheck(queue: Collection<JsonObject>): Int? {
        check.firstOrNull()?.let { return it }
        // Nothing else to ask for: was it the signer that said no to the ones left, or are they broken?
        if (next(queue) == null) {
            val left = queue.filter { it.dmId() in refused && it.dmKind() !in away && isActive(it) }
            left.firstOrNull()?.dmKind()?.let { kind ->
                row[kind] = left.filter { it.dmKind() == kind }.mapNotNullTo(LinkedHashSet()) { it.dmId() }
                return kind
            }
        }
        if (clock() - lastNoAt < AWAY_MS) return null
        return away.firstOrNull { kind -> queue.any { it.dmKind() == kind && isActive(it) } }
    }

    @Synchronized fun checked(kind: Int, opens: Boolean) {
        check -= kind
        val asked = row[kind].orEmpty().toList()
        if (opens) {
            away -= kind
            for (id in asked) if ((refused[id] ?: 0) > 1) settle(id) else { again += id; sure += id }
        } else {
            away += kind
            lastNoAt = clock()
            asked.forEach { refused -= it; again -= it }
        }
        row -= kind
    }

    @Synchronized fun opened(event: JsonObject) {
        event.dmId()?.let { refused -= it; again -= it }
        row -= event.dmKind()
        followUps = 0
    }

    @Synchronized fun failed(event: JsonObject, tookMs: Long) {
        val id = event.dmId() ?: return
        val kind = event.dmKind()
        val times = (refused[id] ?: 0) + 1
        refused[id] = times
        again -= id
        // Silence may be about the signer, even now: then our line is tried once more.
        if (sure.remove(id) && tookMs < SILENT_MS) return settle(id)
        val inARow = row.getOrPut(kind) { LinkedHashSet() }.apply { add(id) }
        if (inARow.size >= IN_A_ROW || times > 1 || tookMs >= SILENT_MS) check += kind
    }

    /** Whether [event] was set aside: refused twice by a signer that works. */
    @Synchronized fun isSetAside(event: JsonObject) = event.dmId() in broken

    /**
     * [id] is set aside: not asked for again by itself. Most are broken, but a signer
     * that limits requests refuses real ones too, so Messages says so in one line.
     */
    @Synchronized fun settle(id: String) {
        broken += id
        refused -= id
        again -= id
    }

    /** Back in the app: what was refused may be asked for once more. */
    @Synchronized fun startOver() {
        again += refused.keys
        sure.clear()
        check.clear()
        away.clear()
        row.clear()
        followUps = 0
    }

    /** Retry: the broken ones too. */
    @Synchronized fun startOverWithAll() {
        broken.clear()
        startOver()
    }

    /** Another account's messages. */
    @Synchronized fun forget() {
        refused.clear()
        startOverWithAll()
        again.clear()
    }

    /** Something in [queue] was refused, or waits for a signer that is away. */
    @Synchronized fun isBlocked(queue: Collection<JsonObject>): Boolean =
        queue.any { isActive(it) && (it.dmId() in refused || it.dmKind() in away) }

    /** The signer is away for something in [queue]. */
    @Synchronized fun isAway(queue: Collection<JsonObject>): Boolean = queue.any { it.dmKind() in away && isActive(it) }

    /** How long until one more look by itself, a few times; null when only a person or a new message starts one. */
    @Synchronized fun followUpMs(queue: Collection<JsonObject>): Long? {
        if (!isAway(queue)) return null
        return FOLLOW_UPS_MS.getOrNull(followUps++)
    }

    companion object {
        const val IN_A_ROW = 2
        const val AWAY_MS = 30_000L
        const val SILENT_MS = 10_000L
        val FOLLOW_UPS_MS = listOf(31_000L, 120_000L, 600_000L)
    }
}

/**
 * What fits in one request to a bunker. The request goes through the bunker's
 * relay as an event, and relays take at most 64 KB by default: a bigger one is
 * turned down there and never reaches the signer, which looks like a signer
 * that is gone. Anyone can send one, so it isn't asked for at all, only
 * counted. Web twin: bunker-size.js.
 */
internal object BunkerRequest {
    const val EVENT_MAX = 65_536

    /** How big the event asking to open [content] is: the request, padded and sealed (NIP-44), as base64, in an event. */
    fun bytes(content: String): Int {
        val request = content.toByteArray().size + 162 // quotes, the id, the method and the other person's key
        val power = Integer.highestOneBit(maxOf(request - 1, 1)) * 2
        val chunk = if (power <= 256) 32 else power / 8
        val padded = chunk * ((request - 1) / chunk + 1)
        return (padded + 71 + 2) / 3 * 4 + 450
    }

    fun fits(event: JsonObject): Boolean {
        val content = event["content"]?.jsonPrimitive?.contentOrNull ?: return true
        // Counting is for the few that come near it.
        return content.length < 20_000 || bytes(content) <= EVENT_MAX
    }
}

/**
 * Does the account's signer open what it surely can: a line sealed here, to this account, by a throwaway key?
 *
 * The line looks like what it stands for. Amber's permissions go by what is inside, not only by the cipher:
 * it can allow plain words and not events. A gift wrap and its seal hold events, so a plain word opened,
 * every real message was refused, and Messages called them broken instead of asking for the permission.
 */
internal suspend fun DMService.opensOurLine(
    kind: Int,
    /** "secret:public" of a new key. Tests replace it: they have no native library. */
    newKey: () -> String? = { com.nostrvault.relay.HavenBridge.generateKeyPair() },
): Boolean = withContext(Dispatchers.IO) {
    val me = nostrService.activeHexPubkey
    runCatching {
        val (sk, pk) = newKey()?.split(":")?.takeIf { it.size == 2 } ?: return@runCatching false
        val word = if (kind == 4) "still there?" else DMRumor().build(pk, me, "still there?")
        val sealed = (if (kind == 4) NIP04Service.encrypt(word, me, sk) else NIP44Service.encrypt(word, me, sk)) ?: return@runCatching false
        val opened = when (dmCryptoMode()) {
            DMCrypto.AMBER ->
                if (kind == 4) amberSignerService.nip04Decrypt(sealed, pk, silentOnly = true)
                else amberSignerService.nip44Decrypt(sealed, pk, silentOnly = true)
            DMCrypto.BUNKER -> bunkerDecryptMutex.withLock {
                when {
                    !ensureDmBunkerConnected(me) -> null
                    kind == 4 -> NIP46Service.nip04Decrypt(pk, sealed)
                    else -> NIP46Service.nip44Decrypt(pk, sealed)
                }
            }
            else -> null
        }
        opened == word
    }.getOrDefault(false)
}

internal fun JsonObject.dmId(): String? = this["id"]?.jsonPrimitive?.contentOrNull
internal fun JsonObject.dmKind(): Int = this["kind"]?.jsonPrimitive?.intOrNull ?: 0

/** Opens what the queue holds, soon. Calls that come while one waits to start are the same call. */
internal fun DMService.openWithBunker(startOver: Boolean = false) {
    if (dmCryptoMode() != DMCrypto.BUNKER) return
    if (startOver) bunkerTries.startOver()
    if (!bunkerAsked.compareAndSet(false, true)) return
    scope.launch(Dispatchers.IO) { drainBunker() }
}

internal suspend fun DMService.drainBunker() {
    decryptDrainMutex.withLock {
        bunkerAsked.set(false)
        val generation = switchGeneration
        while (true) {
            val kind = bunkerTries.toCheck(pendingDecryptQueue)
            if (kind != null) {
                val opens = signerOpensOurLine(kind)
                if (switchGeneration != generation) return
                bunkerTries.checked(kind, opens)
                noteSignerQueue(going = true)
                continue
            }
            val event = bunkerTries.next(pendingDecryptQueue) ?: break
            val id = event.dmId()
            // Already open from another copy, or nothing to open.
            if (id == null || !seenGiftWrapIds.add(id)) { leaveQueue(event, id, generation); continue }
            val asked = System.currentTimeMillis()
            val opened = openQueued(event, id, generation)
            // Another account now: its queue is in memory, and this event is saved with the old one's.
            if (switchGeneration != generation) { seenGiftWrapIds.remove(id); return }
            if (opened) {
                bunkerTries.opened(event)
                leaveQueue(event, id, generation)
            } else {
                seenGiftWrapIds.remove(id)
                bunkerTries.failed(event, System.currentTimeMillis() - asked)
            }
            noteSignerQueue(going = true)
        }
        noteSignerQueue()
        bunkerTries.followUpMs(pendingDecryptQueue)?.let { wait ->
            bunkerFollowUp?.cancel()
            bunkerFollowUp = scope.launch { delay(wait); if (switchGeneration == generation) openWithBunker() }
        }
    }
    savePendingQueue()
}

/**
 * What Messages says about the queue: how many wait, how many a bunker can't
 * take, and whether the signer holds them up. While it is being worked off
 * ([going]) one refusal says nothing yet, or any broken message would flash the banner.
 */
internal fun DMService.noteSignerQueue(going: Boolean = false) {
    val bunker = dmCryptoMode() == DMCrypto.BUNKER
    _pendingDecryptCount.value = signerQueue().size
    tooBigForSigner.value = if (bunker) pendingDecryptQueue.count { !BunkerRequest.fits(it) } else 0
    setAsideForSigner.value = pendingDecryptQueue.count(bunkerTries::isSetAside)
    if (bunker && (!going || bunkerTries.isAway(pendingDecryptQueue))) _decryptBlocked.value = bunkerTries.isBlocked(pendingDecryptQueue)
}

/** The queue without what the signer can't or won't be asked for again. */
internal fun DMService.signerQueue(): List<JsonObject> = pendingDecryptQueue.filter(bunkerTries::isActive)

/** One queued event through the account's signer: false only when the signer didn't open it. */
internal suspend fun DMService.openQueued(event: JsonObject, id: String, generation: Int): Boolean = when (event.dmKind()) {
    1059 -> decryptGiftWrap(event, id, generation)
    4 -> decryptNip04(event, id, generation)
    else -> true
}

internal fun DMService.leaveQueue(event: JsonObject, id: String?, generation: Int) {
    synchronized(switchLock) {
        // The same message can wait in the next account's queue.
        if (switchGeneration != generation) return
        pendingDecryptQueue.remove(event)
        id?.let(queuedDecryptIds::remove)
    }
    noteSignerQueue(going = true)
}

/**
 * The look back pages through years of messages, faster than a signer opens
 * them. With a signer, one page at a time goes in, and only while fewer than
 * [SIGNER_ROOM] wait, so the saved queue stays small. Null when the signer
 * doesn't get on with it: the look back then goes on at a later pass.
 */
internal suspend fun <T> DMService.whenSignerHasRoom(page: suspend () -> T?): T? {
    val mode = dmCryptoMode()
    if (mode != DMCrypto.AMBER && mode != DMCrypto.BUNKER) return page()
    return signerRoom.withLock {
        var left = signerQueue().size
        var stuckMs = 0L
        while (left >= SIGNER_ROOM) {
            delay(1_000)
            val now = signerQueue().size
            stuckMs = if (now < left) 0 else stuckMs + 1_000
            left = now
            if (stuckMs >= 60_000) return@withLock null
        }
        page()
    }
}

/**
 * Whether [content] has the shape of an encrypted message at all. A signer
 * answers "can't" for garbage exactly as it does for a refusal, so garbage is
 * dropped before it is queued, or it would wait there for good.
 */
internal object DMCiphertext {
    fun looksReal(kind: Int, content: String): Boolean = when (kind) {
        // NIP-04: AES-CBC blocks, and a 16-byte iv.
        4 -> {
            val at = content.indexOf("?iv=")
            at > 0 && (bytes(content.take(at))?.let { it > 0 && it % 16 == 0 } ?: false) && bytes(content.substring(at + 4)) == 16
        }
        // NIP-44 v2: version 2, nonce 32, at least 34 of text, mac 32.
        1059 -> (bytes(content) ?: 0) >= 99 && content.startsWith("A") && content[1] in "ghijklmnopqrstuv"
        else -> false
    }

    /** How many bytes [s] is as base64, padded or not; null when it isn't base64. */
    private fun bytes(s: String): Int? {
        val body = s.trimEnd('=')
        if (body.isEmpty() || body.length % 4 == 1) return null
        if (!body.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it == '+' || it == '/' }) return null
        return body.length * 3 / 4
    }
}
