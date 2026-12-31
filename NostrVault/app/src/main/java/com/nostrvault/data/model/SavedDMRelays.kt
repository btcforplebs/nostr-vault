package com.nostrvault.data.model

import kotlinx.serialization.Serializable

/** One person's message relays (kind 10050) as saved in dm_relay_lists.json. Times are epoch seconds. */
@Serializable
data class SavedDMRelays(
    val relays: List<String>,
    /** The list's own date; null when saved by 3.5.4 or older. */
    val at: Long? = null,
    /** When relays were last asked for this list; null when never. */
    val checked: Long? = null,
    /** What a list without a date said before this one replaced it: tried when these relays fail. */
    val before: List<String> = emptyList(),
)
