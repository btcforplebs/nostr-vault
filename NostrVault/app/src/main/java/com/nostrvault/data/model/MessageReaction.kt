package com.nostrvault.data.model

import com.nostrvault.service.CustomEmoji
import kotlinx.serialization.Serializable

/**
 * A NIP-25 kind 7 reaction to a chat message: a sealed one inside a DM (NIP-17 allows kind 7
 * rumors), or an `h`-tagged one in a NIP-29 group. [target] is the message's id: the kind 14/15
 * rumor id in a DM, the kind 9 id in a group. [emojiUrl] is set for a NIP-30 custom emoji, whose
 * [content] is then its `:shortcode:`. Pure, so JVM tests run it.
 */
@Serializable
data class MessageReaction(
    val id: String,
    val target: String,
    val pubkey: String,
    val content: String,
    val emojiUrl: String? = null,
    val createdAt: Long,
)

/**
 * One chip on a bubble: an emoji, how many people sent it, and whether you are one of them.
 * [reactors] are those people (lowercase hex), first sent first, for the who-reacted sheet
 * (MessageReactorsSheet).
 */
data class ReactionChip(
    val content: String,
    val emojiUrl: String?,
    val count: Int,
    val mine: Boolean,
    val reactors: List<String> = emptyList(),
)

object MessageReactions {
    const val KIND = 7
    /** At most this many reactions are kept per chat; the oldest go first. */
    const val MAX_PER_CHAT = 2_000

    /**
     * The reaction in a kind 7, or null when it isn't one. NIP-25: the message it reacts to is the
     * LAST `e` tag. A reaction that names no 64-hex event is dropped.
     */
    fun from(kind: Int, id: String, pubkey: String, content: String, tags: List<List<String>>, createdAt: Long): MessageReaction? {
        if (kind != KIND) return null
        val target = tags.lastOrNull { it.size >= 2 && it[0] == "e" }?.get(1)?.lowercase() ?: return null
        if (!isHex64(target) || id.isEmpty()) return null
        val custom = CustomEmoji.forReaction(content, tags)
        return MessageReaction(
            id = id,
            target = target,
            pubkey = pubkey.lowercase(),
            content = custom?.content ?: content.trim(),
            emojiUrl = custom?.url,
            createdAt = createdAt,
        )
    }

    /**
     * [list] with [reaction] in it. Each id once, and one reaction per person per emoji per
     * message (the newest), so a client that re-sends doesn't count twice. Returns [list] itself
     * when nothing changed.
     */
    fun add(list: List<MessageReaction>, reaction: MessageReaction): List<MessageReaction> {
        if (list.any { it.id == reaction.id }) return list
        val same = list.firstOrNull {
            it.target == reaction.target && it.pubkey == reaction.pubkey && it.content == reaction.content
        }
        if (same != null && same.createdAt >= reaction.createdAt) return list
        val kept = if (same != null) list - same else list
        val next = kept + reaction
        return if (next.size > MAX_PER_CHAT) next.sortedBy { it.createdAt }.takeLast(MAX_PER_CHAT) else next
    }

    /**
     * [incoming] folded into [list] as [add] would one at a time, in one pass:
     * a group's history brings hundreds of reactions, and [add] copies the
     * list for each. Same reactions kept; past [MAX_PER_CHAT], the newest.
     */
    fun addAll(list: List<MessageReaction>, incoming: List<MessageReaction>): List<MessageReaction> {
        if (incoming.isEmpty()) return list
        val ids = list.mapTo(HashSet()) { it.id }
        // One reaction per sender, message and text: the newest.
        val byKey = HashMap<Triple<String, String, String>, MessageReaction>()
        list.forEach { byKey.putIfAbsent(Triple(it.target, it.pubkey, it.content), it) }
        val dropped = HashSet<String>()
        val added = LinkedHashMap<String, MessageReaction>()
        // [ids] is what the list holds right now, as [add] sees it at each step.
        for (r in incoming) {
            if (r.id in ids) continue
            val key = Triple(r.target, r.pubkey, r.content)
            val same = byKey[key]
            if (same != null && same.createdAt >= r.createdAt) continue
            if (same != null) { dropped += same.id; added.remove(same.id); ids.remove(same.id) }
            byKey[key] = r
            ids += r.id
            added[r.id] = r
        }
        if (added.isEmpty()) return list
        val next = list.filter { it.id !in dropped } + added.values
        return if (next.size > MAX_PER_CHAT) next.sortedBy { it.createdAt }.takeLast(MAX_PER_CHAT) else next
    }

    /**
     * [list] without the reactions [ids] names that [deleter] sent: a kind 5 takes back only its
     * own author's reactions (NIP-09).
     */
    fun remove(list: List<MessageReaction>, deleter: String, ids: Collection<String>): List<MessageReaction> {
        val who = deleter.lowercase()
        val gone = ids.toSet()
        val next = list.filterNot { it.pubkey == who && it.id in gone }
        return if (next.size == list.size) list else next
    }

    /**
     * The chips under the message [target], most sent first, then first sent first. [display] maps
     * a reaction's text to the emoji it shows ("+" is a heart), so the two count as one chip; a
     * custom emoji stays its `:shortcode:`.
     */
    fun chips(list: List<MessageReaction>, target: String, me: String, display: (String) -> String = { it }): List<ReactionChip> {
        val mine = me.lowercase()
        return list.filter { it.target == target }
            .sortedBy { it.createdAt }
            .groupBy { if (it.emojiUrl != null) it.content else display(it.content) }
            .map { (content, rs) ->
                val who = rs.map { it.pubkey.lowercase() }.distinct()
                ReactionChip(content, rs.firstNotNullOfOrNull { it.emojiUrl }, who.size, rs.any { it.pubkey == mine }, who)
            }
            .sortedByDescending { it.count }
    }

    /**
     * Your reaction to [target] that a pick of [content] means taking back: the same emoji ("+" and
     * a heart are one, by [display]), or null when the pick is a new reaction.
     */
    fun mine(list: List<MessageReaction>, target: String, me: String, content: String, display: (String) -> String = { it }): MessageReaction? {
        val who = me.lowercase()
        val key = content.trim()
        return list.firstOrNull { r ->
            r.target == target && r.pubkey == who &&
                (if (r.emojiUrl != null || key.startsWith(":")) r.content == key else display(r.content) == display(key))
        }
    }

    /**
     * The who-reacted sheet's rows for [chips]: one section per chip, you first, then first
     * sent first. Your row is the one whose pubkey is [me].
     */
    fun reactorRows(chips: List<ReactionChip>, me: String): List<Pair<ReactionChip, List<String>>> {
        val mine = me.lowercase()
        return chips.map { chip -> chip to chip.reactors.sortedBy { if (it == mine) 0 else 1 } }
    }

    /** The NIP-30 tag to send the same custom emoji as [chip] again; null for a Unicode one. */
    fun emojiTag(chip: ReactionChip): List<String>? {
        val url = chip.emojiUrl ?: return null
        val shortcode = chip.content.trim().removeSurrounding(":")
        if (shortcode.isEmpty() || shortcode == chip.content.trim()) return null
        return listOf("emoji", shortcode, url)
    }

    /** Every message's chips, keyed by message id, for one pass over a chat. */
    fun chipsByTarget(list: List<MessageReaction>, me: String, display: (String) -> String = { it }): Map<String, List<ReactionChip>> =
        list.map { it.target }.distinct().associateWith { chips(list, it, me, display) }

    private fun isHex64(s: String) = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }
}
