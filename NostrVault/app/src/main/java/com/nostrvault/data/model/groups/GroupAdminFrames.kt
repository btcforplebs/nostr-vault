package com.nostrvault.data.model.groups

import java.security.SecureRandom

/**
 * What an admin sends to a NIP-29 group relay: make a group (9007), set its
 * details (9002), remove someone (9001), delete a message (9005), make an
 * invite code (9009) and delete the group (9008). Pure, so JVM tests run it.
 * Apple twin: Models/Groups/GroupAdminFrames.swift (Tory, nv-ui).
 */
object GroupAdminFrames {
    const val EDIT_METADATA = 9002
    const val DELETE_EVENT = 9005
    const val CREATE_GROUP = 9007
    const val DELETE_GROUP = 9008
    const val CREATE_INVITE = 9009

    /** Where a new group goes unless you pick another relay. */
    const val DEFAULT_RELAY = "wss://gang.nostrvault.app"

    private const val ID_ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789"
    /** Codes are read aloud and typed: no 0/o, 1/l/i look-alikes (matches Apple). */
    private const val CODE_ALPHABET = "23456789abcdefghjkmnpqrstuvwxyz"
    const val ID_LENGTH = 12
    const val CODE_LENGTH = 10

    private val random = SecureRandom()

    private fun randomText(length: Int, alphabet: String): String =
        buildString { repeat(length) { append(alphabet[random.nextInt(alphabet.length)]) } }

    /** A new group's id: 12 random letters and digits, which every relay accepts. */
    fun newGroupId(): String = randomText(ID_LENGTH, ID_ALPHABET)

    /** A new invite code: 10 random letters and digits, without look-alikes. */
    fun newInviteCode(): String = randomText(CODE_LENGTH, CODE_ALPHABET)

    fun createTags(ref: GroupRef): List<List<String>> = listOf(listOf("h", ref.groupId))

    /** What a group's details are set to. [closed]: only people let in (by an admin or a code) can join. */
    data class Details(
        val name: String,
        val about: String,
        val picture: String,
        val closed: Boolean,
    ) {
        companion object {
            fun from(info: GroupInfo?): Details =
                Details(info?.name.orEmpty(), info?.about.orEmpty(), info?.picture.orEmpty(), info?.isClosed == true)
        }
    }

    /**
     * A 9002 is a full replace on some relays (pyramid): every field goes out,
     * empty ones as "". [keep] is every other tag of the current 39000
     * (GroupInfo.kept: `livekit`, `supported_kinds`, `public`/`private`…), sent
     * back unchanged so an edit never turns anything off. `public` is added only
     * when it has neither `public` nor `private` (a new group; gang refuses
     * `private`). Order, as on Apple: h, name, about, picture, open|closed, kept.
     */
    fun metadataTags(ref: GroupRef, details: Details, keep: List<List<String>> = emptyList()): List<List<String>> {
        val carried = keep.filter { it.isNotEmpty() && it[0] !in NOT_KEPT }
        val visibility = if (carried.any { it[0] == "public" || it[0] == "private" }) emptyList() else listOf(listOf("public"))
        return listOf(
            listOf("h", ref.groupId),
            listOf("name", details.name.trim()),
            listOf("about", details.about.trim()),
            listOf("picture", details.picture.trim()),
            listOf(if (details.closed) "closed" else "open"),
        ) + carried + visibility
    }

    /** 39000 tags a 9002 doesn't carry back: its address, and the fields it sets itself. */
    val NOT_KEPT = setOf("d", "h", "-", "name", "about", "picture", "open", "closed")

    fun removeTags(ref: GroupRef, pubkey: String): List<List<String>> =
        listOf(listOf("h", ref.groupId), listOf("p", pubkey.lowercase()))

    fun deleteEventTags(ref: GroupRef, eventId: String): List<List<String>> =
        listOf(listOf("h", ref.groupId), listOf("e", eventId.lowercase()))

    fun inviteTags(ref: GroupRef, code: String): List<List<String>> =
        listOf(listOf("h", ref.groupId), listOf("code", code))

    fun deleteGroupTags(ref: GroupRef): List<List<String>> = listOf(listOf("h", ref.groupId))

    /**
     * Whether [me] is in the group's relay-signed 39001 with any role: moderators
     * too, who may remove people and delete messages (gang's AllowAction).
     */
    fun isAdmin(admins: List<GroupMember>?, me: String): Boolean =
        me.isNotEmpty() && admins.orEmpty().any { it.pubkey == me.lowercase() }

    /**
     * Whether [me] holds the `admin` role in the 39001: only that role may edit
     * the group, make it invite only, make codes or delete it (Tron, #3018 low 2).
     */
    fun isFullAdmin(admins: List<GroupMember>?, me: String): Boolean =
        me.isNotEmpty() && admins.orEmpty().any { it.pubkey == me.lowercase() && "admin" in it.roles }

    /** The link that opens Join a group with the group and the code filled in. */
    fun inviteLink(ref: GroupRef, code: String): String =
        "nostrvault://group?ref=" + java.net.URLEncoder.encode(ref.canonicalId, "UTF-8") +
            "&code=" + java.net.URLEncoder.encode(code, "UTF-8")

    /** What Share sends: the link, then the address and code for apps that can't open it. */
    fun inviteText(name: String, ref: GroupRef, code: String): String =
        "Join “$name” on Nostr Vault:\n${inviteLink(ref, code)}\n\nGroup: ${ref.canonicalId}\nInvite code: $code"
}
