package com.nostrvault.data.audio

import java.net.URI

/**
 * Drops the boost-bot and junk notes that make up most podcast talk on relays (design §6: BoostMeBitch, BoostMeBuddy
 * and Boostr_Bot wrote 185 of the newest 500 kind 1 notes on relay.fountain.fm). The WoT gate removes most of them;
 * this catches the ones a follow runs. iOS: Services/Podcast/PodcastSpamFilter.swift (same lists). Android podcast
 * discovery (B5) can use this one rather than a copy.
 */
object AudioSpamRules {
    /** `client` tag names (lowercased, letters and digits only) treated as bots. */
    val BOT_CLIENTS = setOf("boostmebitch", "boostmebuddy", "boostrbot", "bullishboosts", "onlyboosts", "localbitcoiners")

    /** Hosts that only ever appear in junk `r` tags. */
    val JUNK_HOSTS = setOf("example.com", "www.example.com", "localhost")

    /** Any client whose name says "boost" is a boost relay, not a person talking. */
    fun isBotClient(client: String): Boolean {
        val key = client.lowercase().filter { it.isLetterOrDigit() }
        return key in BOT_CLIENTS || "boost" in key
    }

    /** A GUID made of one repeated character (`ffff…`, `gggg…`) is a fake. */
    fun isFakeGuid(guid: String): Boolean {
        val body = guid.lowercase().filter { it != '-' }
        return body.length >= 8 && body.toSet().size <= 1
    }

    /** Whether a note is bot output rather than a person's words. */
    fun isSpam(event: AudioEvent): Boolean {
        event.value("client")?.let { if (isBotClient(it)) return true }
        val rs = event.tags.filter { it.size >= 2 && it[0] == "r" }.map { it[1] }
        return rs.isNotEmpty() && rs.all(::isJunkUrl)
    }

    fun isJunkUrl(s: String): Boolean {
        val host = runCatching { URI(s.trim()).host?.lowercase() }.getOrNull() ?: return true
        return host in JUNK_HOSTS
    }
}
