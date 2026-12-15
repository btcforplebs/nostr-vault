package com.nostrvault.data.model

import java.text.BreakIterator

/**
 * Emoji reactions in voice rooms and on livestreams (voice room plan §5c,
 * Logen go c6cc3969): one pure helper that turns arrivals from either
 * transport into a few bubbles. A port of web `net/reaction-burst.js`
 * (#3302, Tron-reviewed): the same rules and numbers on every app.
 *
 * The contract, the same for all three apps:
 * - Room (private): a LiveKit data message, reliable, topic "nostr.reaction",
 *   payload JSON {"t":"react","e":"<emoji>","n":"<nonce>"} (NIP-29 AV
 *   reactions). Nothing is stored. The sender is the packet's LiveKit
 *   identity (<pubkey>:<rand>, relay-signed). See [ReactionWire]. Rooms
 *   show it on the sender's face ([addFace]), not as bubbles.
 * - Stream (public): kind 7, content = the emoji, tags ["a", <30311
 *   address>, <relay>], ["p", <host>], ["k", "30311"], read with its own
 *   filter, never mixed into the chat's REQ. See
 *   [com.nostrvault.service.LiveReactions].
 */
object ReactionBurst {
    /** At most 5 from one person in any 2 s; the rest are dropped silently. */
    const val SENDER_MAX = 5
    const val SENDER_WINDOW_MS = 2_000L
    /** The same emoji inside 3 s folds into one bubble; each arrival restarts its 3 s fade. */
    const val GROUP_MS = 3_000L
    /** A fifth distinct emoji replaces the bubble with the smallest count (the oldest of those). */
    const val MAX_BUBBLES = 4
    /** Anything older than 10 s when it arrives never floats (the first REQ answer, a rejoin). */
    const val BACKLOG_MS = 10_000L
    /** At most one tap per 300 ms goes out. */
    const val SEND_GAP_MS = 300L
    /** A bubble shows its first 3 senders. */
    const val FACES = 3
    /** At most 20 accepted per second across everyone (fresh keys walk around SENDER_MAX); yours always go. */
    const val BURST_MAX = 20
    /** Seen ids and tracked senders each stay under this; past it the oldest half goes. */
    const val MEMORY_MAX = 2_000

    /** 🎉 fills in when your default is one of the others. */
    val QUICK = listOf("🔥", "😂", "👏", "❤️", "😮", "🎉")

    /** The quick bar: your default reaction first (Settings › Reactions), then the rest, 6 in all, no repeats. */
    fun quickBar(preferred: String? = "❤️"): List<String> {
        val first = oneEmoji(preferred).ifEmpty { "❤️" }
        return (listOf(first) + QUICK.filter { it != first }).take(6)
    }

    /** One emoji grapheme, else "". Never anything else: a reaction is drawn as an emoji, never as text. */
    fun oneEmoji(s: String?): String {
        if (s == null || s.length > 32) return ""
        val t = s.trim()
        if (t.isEmpty()) return ""
        val it = BreakIterator.getCharacterInstance().apply { setText(t) }
        it.first()
        val end = it.next()
        if (end == BreakIterator.DONE || end != t.length) return ""
        return if (pictographic(t.codePointAt(0))) t else ""
    }

    private fun pictographic(cp: Int): Boolean =
        cp in 0x1F000..0x1FAFF || cp in 0x2600..0x27BF || cp in 0x2300..0x23FF || cp in 0x2B00..0x2BFF ||
            cp in 0x2190..0x21FF || cp in 0x25A0..0x25FF || cp in 0x2934..0x2935 ||
            cp == 0x3030 || cp == 0x303D || cp == 0x3297 || cp == 0x3299 || cp == 0xA9 || cp == 0xAE ||
            cp == 0x203C || cp == 0x2049 || cp == 0x2122 || cp == 0x2139

    /** One reaction from either transport. Rooms use a random [id], streams the event id. */
    data class Arrival(
        val id: String,
        val from: String,
        val emoji: String,
        val at: Long,
        val mine: Boolean = false,
        /** A NIP-30 custom emoji's image; [emoji] is then `:shortcode:` (voice rooms only). */
        val image: String? = null,
    )

    data class Bubble(
        val key: String,
        val emoji: String,
        val count: Int,
        val faces: List<String>,
        val startAt: Long,
        val lastAt: Long,
        val mine: Boolean,
    )

    /** One per room or stream on screen. Not thread-safe: use it from one thread (Main). */
    class Burst {
        internal var seen = LinkedHashSet<String>()
        internal var senders = LinkedHashMap<String, MutableList<Long>>()
        internal var recent = ArrayList<Long>()
        var bubbles: List<Bubble> = emptyList()
            internal set
        val seenCount: Int get() = seen.size
        val senderCount: Int get() = senders.size
    }

    /** Keeps memory bounded however many ids or fresh keys arrive: called on every path that remembers something. */
    private fun trim(b: Burst, now: Long) {
        if (b.seen.size > MEMORY_MAX) b.seen = LinkedHashSet(b.seen.toList().takeLast(MEMORY_MAX / 2))
        if (b.senders.size > MEMORY_MAX) {
            b.senders.entries.removeAll { (_, ts) -> ts.isEmpty() || now - ts.last() >= SENDER_WINDOW_MS }
            if (b.senders.size > MEMORY_MAX) {
                b.senders = LinkedHashMap<String, MutableList<Long>>().apply {
                    b.senders.entries.toList().takeLast(MEMORY_MAX / 2).forEach { (k, v) -> put(k, v) }
                }
            }
        }
    }

    /** The bubbles still on screen at [now] (each lasts GROUP_MS after its last arrival), oldest first. */
    fun live(b: Burst, now: Long): List<Bubble> = b.bubbles.filter { now - it.lastAt < GROUP_MS }

    /** When the next bubble fades, in ms from [now], or null when none is up (no timer runs then). */
    fun nextFade(b: Burst, now: Long): Long? =
        live(b, now).minOfOrNull { it.lastAt + GROUP_MS - now }?.coerceAtLeast(0L)

    /**
     * Takes one reaction into [b]. -> true when the screen changes. Drops: a
     * repeat id (the same kind 7 from every relay, or your own echo), a bad
     * emoji, a sender over 5 in 2 s, more than 20 in 1 s from everyone (not
     * yours), anything older than 10 s.
     */
    fun add(b: Burst, r: Arrival, now: Long): Boolean {
        val emoji = oneEmoji(r.emoji)
        if (emoji.isEmpty() || !admit(b, r, now)) return false
        val up = live(b, now)
        val have = up.firstOrNull { it.emoji == emoji }
        if (have != null) {
            val faces = if (r.from !in have.faces && have.faces.size < FACES) have.faces + r.from else have.faces
            val next = have.copy(count = have.count + 1, lastAt = now, faces = faces, mine = have.mine || r.mine)
            b.bubbles = up.map { if (it === have) next else it }
            return true
        }
        var kept = up
        if (kept.size >= MAX_BUBBLES) {
            val out = kept.reduce { a, x -> if (x.count < a.count || (x.count == a.count && x.startAt < a.startAt)) x else a }
            kept = kept.filter { it !== out }
        }
        b.bubbles = kept + Bubble(r.id, emoji, 1, listOf(r.from), now, now, r.mine)
        return true
    }

    /**
     * The shared gate of [add] and [addFace]: a repeat id, a sender over 5
     * in 2 s, more than 20 in 1 s from everyone (not yours) and anything
     * older than 10 s are dropped. -> true when [r] is taken (and counted).
     */
    private fun admit(b: Burst, r: Arrival, now: Long): Boolean {
        if (r.id.isEmpty() || r.from.isEmpty() || r.id in b.seen) return false
        trim(b, now)
        if (!r.mine && now - r.at > BACKLOG_MS) { b.seen.add(r.id); return false }
        val recent = (b.senders[r.from] ?: mutableListOf()).filterTo(mutableListOf()) { now - it < SENDER_WINDOW_MS }
        if (recent.size >= SENDER_MAX) { b.senders[r.from] = recent; return false }
        b.recent.removeAll { now - it >= 1_000L }
        if (!r.mine && b.recent.size >= BURST_MAX) return false
        b.seen.add(r.id)
        b.recent.add(now)
        recent.add(now); b.senders[r.from] = recent
        return true
    }

    // Voice rooms (Logen go e11876a8): no bubbles. Each reaction shows on the
    // sender's own face, where the mute icon sits, and fades; a new one from
    // them replaces it and starts again. The same caps as the bubbles.

    /** How long a reaction stays on a face. */
    const val FACE_MS = 2_500L

    /** The reaction on one person's face. [key] changes on every send, so it pops in again. */
    data class Face(val key: String, val emoji: String, val image: String?, val at: Long, val mine: Boolean)

    /** One per room on screen. Not thread-safe: use it from one thread (Main). */
    class Faces {
        internal val burst = Burst()
        /** By sender pubkey (lowercase). */
        var shown: Map<String, Face> = emptyMap()
            internal set
    }

    /** A reaction's emoji as drawn: one emoji, or `:shortcode:` with an https image. "" when neither. */
    private fun faceEmoji(r: Arrival): String =
        if (r.image != null) {
            val code = r.emoji.removeSurrounding(":")
            if (r.emoji.length > 2 && r.emoji.startsWith(":") && r.emoji.endsWith(":") &&
                ReactionWire.custom(code, r.image) != null
            ) r.emoji else ""
        } else {
            ReactionWire.emoji(r.emoji)
        }

    /** Takes one room reaction onto its sender's face. -> true when the screen changes. */
    fun addFace(f: Faces, r: Arrival, now: Long): Boolean {
        val emoji = faceEmoji(r)
        if (emoji.isEmpty() || !admit(f.burst, r, now)) return false
        val who = r.from.lowercase()
        f.shown = liveFaces(f, now) + (who to Face(r.id, emoji, r.image, now, r.mine))
        return true
    }

    /** The faces still showing a reaction at [now]. */
    fun liveFaces(f: Faces, now: Long): Map<String, Face> = f.shown.filterValues { now - it.at < FACE_MS }

    /** When the next face reaction fades, in ms from [now], or null when none is up. */
    fun nextFaceFade(f: Faces, now: Long): Long? =
        liveFaces(f, now).values.minOfOrNull { it.at + FACE_MS - now }?.coerceAtLeast(0L)

    /**
     * Your own room sends: one per 300 ms and at most 5 in any 2 s, the cap
     * everyone else drops past, so nothing goes out that no one would show.
     */
    class RoomSendGate {
        private val sent = ArrayDeque<Long>()
        @Synchronized
        fun allow(now: Long): Boolean {
            while (sent.isNotEmpty() && now - sent.first() >= SENDER_WINDOW_MS) sent.removeFirst()
            if (sent.isNotEmpty() && now - sent.last() < SEND_GAP_MS) return false
            if (sent.size >= SENDER_MAX) return false
            sent.addLast(now)
            return true
        }
    }

    /** The local send throttle: one tap per 300 ms goes out. */
    class SendGate {
        private var last = Long.MIN_VALUE
        fun allow(now: Long): Boolean =
            if (last == Long.MIN_VALUE || now - last >= SEND_GAP_MS) { last = now; true } else false
    }
}
