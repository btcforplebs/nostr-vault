package com.nostrvault.service

import com.nostrvault.service.DMService.Companion.SIGNER_ROOM
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * What a bunker hasn't opened yet. Every message for a bunker account goes
 * through [DMService.pendingDecryptQueue], which is saved with the account, and
 * leaves it only once opened. A message the signer refused, or never answered,
 * used to be dropped without a word; now it waits there and Messages says so,
 * with Retry (the banner Amber accounts already had).
 *
 * One request at a time. A refused message is not asked for again until a
 * person comes back to the app or taps Retry. After [AWAY_AFTER] failures in a
 * row the signer counts as away: the rest wait instead of each running into its
 * timeout, and one is tried now and then to see whether it is back.
 */
internal class DMBunkerTries(private val clock: () -> Long = System::currentTimeMillis) {
    private val refused = HashSet<String>()
    /** Failures in a row, by kind: a signer may allow one kind of message and not the other. */
    private val streak = HashMap<Int, Int>()
    private var lastFailAt = 0L
    private var followUps = 0

    /** The next message worth asking for, or null when all that is left has to wait. */
    @Synchronized fun next(queue: Collection<JsonObject>): JsonObject? {
        val waited = clock() - lastFailAt >= AWAY_MS
        return queue.firstOrNull { it.dmId() !in refused && (waited || !away(it.dmKind())) }
    }

    private fun away(kind: Int) = (streak[kind] ?: 0) >= AWAY_AFTER

    @Synchronized fun opened(event: JsonObject) {
        // The signer is back: what failed while it was away gets another go.
        if (away(event.dmKind())) refused.clear()
        streak.clear()
        followUps = 0
    }

    @Synchronized fun failed(event: JsonObject, tookMs: Long) {
        event.dmId()?.let(refused::add)
        lastFailAt = clock()
        // A quick no is about this kind of message; silence is about the signer.
        val kinds = if (tookMs >= SILENT_MS) listOf(4, 1059) else listOf(event.dmKind())
        kinds.forEach { streak[it] = (streak[it] ?: 0) + 1 }
    }

    /** Back in the app, or Retry: everything may be asked for once more. */
    @Synchronized fun startOver() {
        refused.clear()
        streak.clear()
        followUps = 0
    }

    /** Something in [queue] was refused, or waits for a signer that is away. */
    @Synchronized fun isBlocked(queue: Collection<JsonObject>): Boolean =
        queue.any { it.dmId() in refused || away(it.dmKind()) }

    /** How long until one more look by itself, a few times; null when only a person or a new message starts one. */
    @Synchronized fun followUpMs(queue: Collection<JsonObject>): Long? {
        if (queue.none { away(it.dmKind()) }) return null
        return FOLLOW_UPS_MS.getOrNull(followUps++)
    }

    companion object {
        const val AWAY_AFTER = 2
        const val AWAY_MS = 30_000L
        const val SILENT_MS = 10_000L
        val FOLLOW_UPS_MS = listOf(31_000L, 120_000L, 600_000L)
    }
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
            val event = bunkerTries.next(pendingDecryptQueue) ?: break
            val id = event.dmId()
            // Already open from another copy, or nothing to open.
            if (id == null || !seenGiftWrapIds.add(id)) { leaveQueue(event, id); continue }
            val asked = System.currentTimeMillis()
            val opened = openQueued(event, id, generation)
            // Another account now: its queue is in memory, and this event is saved with the old one's.
            if (switchGeneration != generation) { seenGiftWrapIds.remove(id); return }
            if (opened) {
                bunkerTries.opened(event)
                leaveQueue(event, id)
            } else {
                seenGiftWrapIds.remove(id)
                bunkerTries.failed(event, System.currentTimeMillis() - asked)
                // To the back, so the next look starts with one that hasn't failed.
                if (pendingDecryptQueue.remove(event)) pendingDecryptQueue.add(event)
            }
            _decryptBlocked.value = bunkerTries.isBlocked(pendingDecryptQueue)
        }
        _decryptBlocked.value = bunkerTries.isBlocked(pendingDecryptQueue)
        _pendingDecryptCount.value = pendingDecryptQueue.size
        bunkerTries.followUpMs(pendingDecryptQueue)?.let { wait ->
            bunkerFollowUp?.cancel()
            bunkerFollowUp = scope.launch { delay(wait); if (switchGeneration == generation) openWithBunker() }
        }
    }
    savePendingQueue()
}

/** One queued event through the account's signer: false only when the signer didn't open it. */
internal suspend fun DMService.openQueued(event: JsonObject, id: String, generation: Int): Boolean = when (event.dmKind()) {
    1059 -> decryptGiftWrap(event, id, generation)
    4 -> decryptNip04(event, id, generation)
    else -> true
}

internal fun DMService.leaveQueue(event: JsonObject, id: String?) {
    pendingDecryptQueue.remove(event)
    id?.let(queuedDecryptIds::remove)
    _pendingDecryptCount.value = pendingDecryptQueue.size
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
        var left = pendingDecryptQueue.size
        var stuckMs = 0L
        while (left >= SIGNER_ROOM) {
            delay(1_000)
            val now = pendingDecryptQueue.size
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
