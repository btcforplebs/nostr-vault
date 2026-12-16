package com.nostrvault.data.model.groups

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.security.MessageDigest

/**
 * Who invited whom among a group's members, shown read-only in group info
 * (Logen 12-16). Apple twin: Models/Groups/RelayMemberTree.swift (#3779);
 * web twin: net/group-member-tree.js (#3790).
 *
 * - The group's members (39002) carry no inviter, and neither do a relay's
 *   13534 / 8000.
 * - pyramid's NIP-86 `listallowedpubkeys` does: one entry per member, reason
 *   "invited by root" or "invited by nostr:npub1…, nostr:npub1…". Any
 *   NIP-98-signed caller may ask, and it only reads. Nothing here ever adds
 *   anyone.
 * - Without that answer (an account that can't sign, another kind of relay,
 *   an error) the list is flat.
 *
 * Pure, so JVM tests run it. The read itself: ui/screens/groups/GroupMemberTreeLoader.kt.
 */
object GroupMemberTree {
    /** The deepest indent shown; deeper members sit at this level. */
    const val MAX_DEPTH = 6
    const val LIST_BODY = """{"method":"listallowedpubkeys","params":[]}"""
    const val RPC_TYPE = "application/nostr+json+rpc"

    /** One line of the list: [depth] 0 is the top; [parent] the inviter it sits under ("" at the top). */
    data class Row(val pubkey: String, val depth: Int, val parent: String, val invitedBy: List<String>)

    /** The relay's NIP-86 address: its own URL over http(s), path kept. Null for anything else. */
    fun managementUrl(relay: String): String? {
        val s = relay.trim()
        val scheme = when {
            s.startsWith("wss://", ignoreCase = true) -> "https"
            s.startsWith("ws://", ignoreCase = true) -> "http"
            else -> return null
        }
        val rest = s.substringAfter("://")
        val host = rest.substringBefore('/').substringBefore('?').substringBefore('#').lowercase()
        if (host.isEmpty()) return null
        val path = rest.substringAfter('/', "").substringBefore('?').substringBefore('#').trimEnd('/')
        return "$scheme://$host/" + path
    }

    /** The kind 27235 tags for the POST: `u` the management URL, `method` POST, `payload` the body's sha256. */
    fun authTags(url: String, body: String = LIST_BODY): List<List<String>> =
        listOf(listOf("u", url), listOf("method", "POST"), listOf("payload", sha256Hex(body)))

    /** "invited by root, nostr:npub1…" -> the npubs' hex keys, root left out. */
    fun invitersFromReason(reason: String?): List<String> {
        val text = reason?.trim().orEmpty()
        val prefix = "invited by "
        if (!text.lowercase().startsWith(prefix)) return emptyList()
        val out = mutableListOf<String>()
        for (part in text.substring(prefix.length).split(',')) {
            val token = part.trim().lowercase().removePrefix("nostr:")
            val hex = when {
                token.startsWith("npub1") -> Bech32Tlv.decode(token, "npub")?.takeIf { it.size == 32 }?.let(::toHex)
                GroupWireEvent.isHex64(token) -> token
                else -> null
            }
            if (hex != null && hex !in out) out += hex
        }
        return out
    }

    /**
     * Each member's inviters from the relay's answer: pubkey -> [inviter]. Null
     * when it isn't one (an error, or a relay that doesn't do the method). An
     * inviter of "root" means the relay itself: the member is at the top.
     */
    fun invitersFromResponse(body: String): Map<String, List<String>>? {
        val obj = runCatching { Json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return null
        val error = (obj["error"] as? JsonPrimitive)?.contentOrNull
        if (!error.isNullOrEmpty()) return null
        val result = obj["result"] as? JsonArray ?: return null
        val out = LinkedHashMap<String, List<String>>()
        for (entry in result) {
            val e = entry as? JsonObject ?: continue
            val key = (e["pubkey"] as? JsonPrimitive)?.contentOrNull?.lowercase() ?: continue
            if (!GroupWireEvent.isHex64(key)) continue
            out[key] = invitersFromReason((e["reason"] as? JsonPrimitive)?.contentOrNull)
        }
        return out
    }

    /**
     * The tree as rows, top first. Each member sits under their first inviter
     * who is also shown; anyone the answer doesn't name, or whose inviters
     * aren't here, is at the top. `invitedBy` is every inviter the relay named
     * (shown or not), so a row at the top can still say who invited them.
     * Siblings keep [members]' order. A loop (A invited B, B invited A) has no
     * top: shown flat after the rest.
     */
    fun rows(members: List<String>, inviters: Map<String, List<String>>): List<Row> {
        val shown = members.toSet()
        val children = LinkedHashMap<String, MutableList<String>>()
        val top = mutableListOf<String>()
        val parentOf = HashMap<String, String>()
        for (m in members) {
            val live = inviters[m].orEmpty().filter { it != m && it in shown }
            parentOf[m] = live.firstOrNull().orEmpty()
            if (live.isEmpty()) top += m else children.getOrPut(live[0]) { mutableListOf() } += m
        }
        val out = mutableListOf<Row>()
        val seen = HashSet<String>()
        fun walk(key: String, depth: Int) {
            if (!seen.add(key)) return
            out += Row(key, minOf(depth, MAX_DEPTH), parentOf[key].orEmpty(), inviters[key].orEmpty())
            children[key]?.forEach { walk(it, depth + 1) }
        }
        top.forEach { walk(it, 0) }
        members.forEach { if (it !in seen) walk(it, 0) }
        return out
    }

    /** No inviters known: everyone at the top, in [members]' order. */
    fun flatRows(members: List<String>): List<Row> = members.map { Row(it, 0, "", emptyList()) }

    /** The line under a row's name: who invited them besides the person they sit under. "" when nothing to add. */
    fun inviterLine(row: Row, nameOf: (String) -> String): String {
        val others = row.invitedBy.filter { it != row.parent && it != row.pubkey }
        if (others.isEmpty()) return ""
        return (if (row.parent.isNotEmpty()) "Also invited by " else "Invited by ") + others.joinToString(", ") { nameOf(it) }
    }

    private fun sha256Hex(text: String): String =
        toHex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8)))

    private fun toHex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
}
