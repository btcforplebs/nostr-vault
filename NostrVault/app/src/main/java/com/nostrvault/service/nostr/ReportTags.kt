package com.nostrvault.service

/**
 * The tags of a NIP-56 report (kind 1984). The report type goes as the 3rd entry of the tag naming what is
 * reported: `["e", id, "spam"]` for a note (its author in a plain `["p", pubkey]`), `["p", pubkey, "spam"]` for a
 * person. No separate `reason` tag: readers look for the type on e/p. Twins: ReportTags.swift, web net/reports.js.
 */
object ReportTags {
    /** NIP-56's report types. */
    val TYPES = setOf("nudity", "malware", "profanity", "illegal", "spam", "impersonation", "other")

    /** The NIP-56 type for a reason the report dialog offers. NIP-56 has no "violence", so that one (and anything
     *  unknown) goes out as "other". */
    fun type(reason: String): String = reason.trim().lowercase().let { if (it in TYPES) it else "other" }

    /** Reporting a note by [pubkey]. */
    fun event(id: String, pubkey: String, reason: String): List<List<String>> =
        listOf(listOf("e", id, type(reason)), listOf("p", pubkey))

    /** Reporting a person. */
    fun user(pubkey: String, reason: String): List<List<String>> = listOf(listOf("p", pubkey, type(reason)))
}
