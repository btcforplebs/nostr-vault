package com.nostrvault.data.podcast

import kotlinx.serialization.Serializable

/**
 * "Someone else is posting as <show>" (Tron S4). A show key can't be revoked, so the only way the owner learns of a
 * leak is to notice show events none of their devices signed. Every show signature is logged ([ShowPublishLog],
 * merged across devices through the owner's Vault); any show event of a watched kind that isn't in the log is a
 * suspect. Pure; Apple twin `ShowTheftAlarm.swift`.
 */
object ShowTheftAlarm {
    val WATCHED_KINDS: Set<Int> = setOf(0, 54, 10002, 10154)

    data class Seen(val id: String, val pubkey: String, val kind: Int, val createdAt: Long)

    /**
     * Events [show] signed that this account never signed. [since] is when this account got the key: older events
     * (a show imported from another app) aren't suspects.
     */
    fun suspects(events: List<Seen>, show: String, signed: Set<String>, since: Long): List<Seen> {
        val s = show.lowercase()
        return events.filter {
            it.pubkey.lowercase() == s && it.kind in WATCHED_KINDS && it.createdAt >= since && it.id.lowercase() !in signed
        }
    }
}

/**
 * The ids a show key signed on this account's devices, newest last, capped. Shared only through the owner's Vault
 * `/private` (encrypted with the backup).
 */
@Serializable
data class ShowPublishLog(val ids: List<String> = emptyList()) {
    val set: Set<String> get() = ids.toSet()

    fun adding(id: String): ShowPublishLog {
        val k = id.lowercase()
        if (k in ids) return this
        val next = ids + k
        return ShowPublishLog(if (next.size > CAP) next.drop(next.size - CAP) else next)
    }

    /** Another device's log folded in; order kept, newest last. */
    fun merging(other: ShowPublishLog): ShowPublishLog = other.ids.fold(this) { log, id -> log.adding(id) }

    companion object {
        const val CAP = 2_000
    }
}
