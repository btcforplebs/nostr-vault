package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupKinds
import com.nostrvault.data.model.groups.GroupMember
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupWireEvent
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/**
 * Being taken out of a group (9001) and a group being deleted (9008), so a voice room you no longer belong in ends at
 * once. What the relay had stored when the group was opened may be from an earlier stay, and it comes again after
 * every reconnect: it is remembered before anyone asks who signed it, since the relay's key and the admin list usually
 * aren't in yet. Apple twin: `GroupRemovals` and `GroupRouting.endsMembership`.
 */
internal class GroupRemovals {
    private val seen = HashSet<String>()

    /** Whether this one takes you out now. [loaded]: the stored events are all in. */
    fun counts(id: String, loaded: Boolean, endsMembership: Boolean): Boolean {
        if (!loaded) { seen += id; return false }
        return endsMembership && seen.add(id)
    }

    fun clear() = seen.clear()

    companion object {
        const val DELETE_GROUP = GroupAdminFrames.DELETE_GROUP

        fun filter(ref: GroupRef, limit: Int = 20): JsonObject = buildJsonObject {
            putJsonArray("kinds") { add(JsonPrimitive(GroupKinds.REMOVE_USER)); add(JsonPrimitive(DELETE_GROUP)) }
            putJsonArray("#h") { add(JsonPrimitive(ref.groupId)) }
            put("limit", limit)
        }

        /** A 9001 naming [member] or a 9008, from the relay ([relayKey]) or an admin it lists. */
        fun endsMembership(event: GroupWireEvent, ref: GroupRef, member: String, admins: List<GroupMember>?, relayKey: String?): Boolean {
            if (event.firstTagValue("h") != ref.groupId) return false
            val about = when (event.kind) {
                GroupKinds.REMOVE_USER -> event.tags.any { it.size >= 2 && it[0] == "p" && it[1].equals(member, ignoreCase = true) }
                DELETE_GROUP -> true
                else -> false
            }
            return about && ((!relayKey.isNullOrEmpty() && event.pubkey == relayKey) || admins.orEmpty().any { it.pubkey == event.pubkey })
        }

        /**
         * Whether the relay's new member list drops [member], who was on the one before. A list that never named them
         * says nothing: some relays leave people out.
         */
        fun dropsMember(member: String, before: List<GroupMember>?, after: List<GroupMember>): Boolean {
            val me = member.lowercase()
            return before.orEmpty().any { it.pubkey == me } && after.none { it.pubkey == me }
        }

        /** Whether [ref] just left the list (you left or deleted it). A group listened to without joining was never in it. */
        fun lostGroup(ref: GroupRef?, before: Set<GroupRef>, after: Set<GroupRef>): Boolean =
            ref != null && ref in before && ref !in after
    }
}
