package com.nostrvault.ui.screens.dm

import com.nostrvault.data.model.DMRoom
import com.nostrvault.data.model.DMRoomDelivery
import com.nostrvault.data.model.FeedProfile

/**
 * How a conversation with several people (DMRoom) is named on screen: "Alice, Bob and 2 others" in
 * the inbox and the thread's title, with the first member's picture. A one-to-one thread is named
 * by its person as before.
 */
internal object DMRoomNames {
    fun name(pubkey: String, profiles: Map<String, FeedProfile>): String =
        profiles[pubkey]?.bestName ?: (pubkey.take(8) + "…")

    /** The room's title, or null for a one-to-one thread. */
    fun title(id: String, profiles: Map<String, FeedProfile>): String? =
        if (!DMRoom.isRoom(id)) null else DMRoomDelivery.title(DMRoom.members(id).map { name(it, profiles) })

    /** Whose picture and profile stand for conversation [id]: its person, or a room's first member. */
    fun face(id: String): String = DMRoom.members(id).firstOrNull() ?: id

    /** Everyone whose profile the conversations need. */
    fun people(ids: List<String>): List<String> = ids.flatMap { DMRoom.members(it) }.distinct()
}
