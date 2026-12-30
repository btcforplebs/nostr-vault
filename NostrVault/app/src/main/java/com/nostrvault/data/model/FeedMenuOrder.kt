package com.nostrvault.data.model

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Which feeds the feed picker lists, and in what order. The reader edits
 * both; stored as enum names so a feed added in a later version still
 * appears (at its default place) and one that was removed is dropped.
 * iOS: FeedMenuOrder (Models/FeedLayoutMode.swift).
 */
object FeedMenuOrder {
    /**
     * The feeds to list, in the reader's order. New feeds the stored order
     * doesn't know about go in after the feed that precedes them by default.
     */
    fun ordered(stored: List<String>, defaults: List<String>): List<String> {
        val seen = HashSet<String>()
        val out = stored.filter { it in defaults && seen.add(it) }.toMutableList()
        for ((index, value) in defaults.withIndex()) {
            if (value in seen) continue
            val before = defaults.subList(0, index).lastOrNull { it in out }
            out.add(before?.let { out.indexOf(it) + 1 } ?: 0, value)
            seen.add(value)
        }
        return out
    }

    /** [ordered], less the hidden feeds. [pinned] (the home feed) can't be hidden. */
    fun visible(stored: List<String>, hidden: List<String>, defaults: List<String>, pinned: String): List<String> {
        val hiddenSet = hidden.toSet() - pinned
        return ordered(stored, defaults).filter { it !in hiddenSet }
    }

    /**
     * The starred feeds: the feed picker lists only these, at most [max], in
     * the reader's order, with a last "More feeds" row for the rest.
     * [starred] is null until the reader first stars or unstars a feed in the
     * new list. Until then a reader who never touched the old show/hide editor
     * gets [defaultStarred]; one who did keeps the first [max] feeds the old
     * picker showed, so a picker they set up stays as they left it: a feed that
     * came [later] than that editor doesn't push one of theirs out.
     */
    fun starred(
        stored: List<String>,
        hidden: List<String>,
        starred: List<String>?,
        defaults: List<String>,
        defaultStarred: List<String>,
        pinned: String,
        max: Int = MAX_STARRED,
        later: Set<String> = emptySet(),
    ): List<String> {
        val ordered = ordered(stored, defaults)
        val set = when {
            starred != null -> starred.toSet()
            stored.isEmpty() && hidden.isEmpty() -> defaultStarred.toSet()
            else -> visible(stored, hidden, defaults, pinned).toSet() - later
        }
        return capped(ordered, set, pinned, max)
    }

    /**
     * [set] in [ordered]'s order, at most [max], [pinned] always among them
     * (the home feed is always starred and counts toward the cap, as on iOS
     * and web): a saved list without it gets it back, and the last other
     * feed makes room for it when the list is full.
     */
    fun capped(ordered: List<String>, set: Set<String>, pinned: String, max: Int = MAX_STARRED): List<String> {
        val others = ordered.filter { it in set && it != pinned }.take(max - 1).toSet()
        return ordered.filter { it == pinned || it in others }
    }

    /**
     * The feed picker's cap: ten feeds plus "More feeds" (six until Logen
     * 2026-12-10, fa5006a0; same on iOS and web).
     */
    const val MAX_STARRED = 10

    fun decode(string: String): List<String> = string.split(",").filter { it.isNotEmpty() }

    fun encode(values: List<String>): String = values.joinToString(",")
}

/**
 * The reader's feed picker settings: order and starred feeds. The picker
 * lists the starred feeds (at most ten) and a last "More feeds" row that
 * opens the full list, where any feed can be opened, starred or unstarred.
 * Read by the feed's own picker, the hold Feed tab picker and its
 * accessibility actions, so all three list the same feeds in the same order.
 * `hidden` is the old show/hide editor's list, read only to carry a reader's
 * picker over the first time (see [FeedMenuOrder.starred]).
 */
object FeedMenuSettings {
    private const val PREFS = "feed_menu"
    private const val ORDER_KEY = "order"
    private const val HIDDEN_KEY = "hidden"
    private const val STARRED_KEY = "starred"
    private const val GROUPS_OFFERED_KEY = "groups_offered"

    /** The home feed: always starred (one of the ten); the old editor never let you hide it either. */
    val PINNED = FeedMode.FOLLOWING
    const val MAX_STARRED = FeedMenuOrder.MAX_STARRED

    /** Starred on a new install (same on iOS and web). Everything else is under More feeds. */
    val DEFAULT_STARRED = listOf(
        FeedMode.FOLLOWING, FeedMode.DISCOVERY, FeedMode.POPULAR,
        FeedMode.MEDIA, FeedMode.REELS, FeedMode.LIVE,
    )

    private val defaults: List<String> get() = FeedMode.entries.map { it.name }

    /** [starred] null: the reader hasn't used the starred list yet. */
    data class Stored(val order: String = "", val hidden: String = "", val starred: String? = null)

    private var prefs: SharedPreferences? = null
    private val _stored = MutableStateFlow(Stored())
    val stored: StateFlow<Stored> = _stored.asStateFlow()

    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        _stored.value = Stored(
            p.getString(ORDER_KEY, "") ?: "",
            p.getString(HIDDEN_KEY, "") ?: "",
            p.getString(STARRED_KEY, null),
        )
    }

    /** Every feed, in the reader's order: the More feeds list. */
    fun menuOrder(stored: Stored = _stored.value): List<FeedMode> =
        FeedMenuOrder.ordered(FeedMenuOrder.decode(stored.order), defaults).mapNotNull(::modeNamed)

    /** The feeds the pickers list (the starred ones), in the reader's order. */
    fun menuModes(stored: Stored = _stored.value): List<FeedMode> =
        FeedMenuOrder.starred(
            FeedMenuOrder.decode(stored.order),
            FeedMenuOrder.decode(stored.hidden),
            stored.starred?.let(FeedMenuOrder::decode),
            defaults,
            DEFAULT_STARRED.map { it.name },
            PINNED.name,
            later = setOf(FeedMode.GROUPS.name),
        ).mapNotNull(::modeNamed)

    fun starred(stored: Stored = _stored.value): Set<FeedMode> = menuModes(stored).toSet()

    /**
     * The default order and stars are stored as unset, so later versions'
     * defaults still apply. More than [MAX_STARRED] starred keeps the first
     * ones in [order]; the editor refuses an eleventh before it gets here.
     */
    fun save(order: List<FeedMode>, starred: Set<FeedMode>) {
        val kept = FeedMenuOrder.capped(order.map { it.name }, starred.map { it.name }.toSet(), PINNED.name)
            .mapNotNull(::modeNamed)
        val isDefault = order == FeedMode.entries && kept == DEFAULT_STARRED
        val next = Stored(
            order = if (order == FeedMode.entries) "" else FeedMenuOrder.encode(order.map { it.name }),
            hidden = "",
            starred = if (isDefault) null else FeedMenuOrder.encode(kept.map { it.name }),
        )
        _stored.value = next
        prefs?.edit()?.apply {
            putString(ORDER_KEY, next.order)
            remove(HIDDEN_KEY)
            if (next.starred == null) remove(STARRED_KEY) else putString(STARRED_KEY, next.starred)
        }?.apply()
    }

    /**
     * Someone's first group: Groups joins the starred feeds, once on this
     * device and only while there is room. Taking its star off again sticks.
     */
    fun offerGroups() {
        val p = prefs ?: return
        if (p.getBoolean(GROUPS_OFFERED_KEY, false)) return
        p.edit().putBoolean(GROUPS_OFFERED_KEY, true).apply()
        withGroups(starred())?.let { save(menuOrder(), it) }
    }

    /** [starred] with Groups in it; null when it is there already or the picker is full. */
    fun withGroups(starred: Set<FeedMode>): Set<FeedMode>? =
        if (FeedMode.GROUPS in starred || starred.size >= MAX_STARRED) null else starred + FeedMode.GROUPS

    private fun modeNamed(name: String): FeedMode? = FeedMode.entries.find { it.name == name }
}
