package com.nostrvault.data.podcast

import com.nostrvault.relay.PublicRelayList
import com.nostrvault.service.audio.AudioPublishPlan
import com.nostrvault.service.audio.PublishedAudio
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.UUID

/** An event before it is signed: what a builder hands the signer. Apple twin `AudioEventTemplate`. */
data class AudioEventTemplate(val kind: Int, val content: String, val tags: List<List<String>>)

/**
 * Builds the NIP-F4 events a show publishes (F4 design §1b, §1d). Pure, so tests check our own readers
 * ([PodcastDiscoveryIndex], [PodcastNostrShowBuilder]) read what we write. Who signs what:
 * - the **show key** ([ShowSigner]): 10154, 54, the show's 0, 10002, 10063;
 * - the **owner**: 10064 and 10164 (both kinds until nips PR 2535 settles).
 * Apple twin `PodcastEventBuilder.swift`.
 */
object PodcastEventBuilder {
    @Serializable
    data class Show(
        val title: String,
        val description: String = "",
        val image: String? = null,
        val websites: List<String> = emptyList(),
        /** The owner, written as `p` host. Readers verify it against the owner's 10064/10164 (R0). */
        val owner: String,
        val cohosts: List<String> = emptyList(),
        /** NIP-73 `podcast:guid`, made once and kept (a UUID, lowercased). */
        val guid: String,
        val categories: List<String> = emptyList(),
        val language: String? = null,
    )

    data class Episode(
        val title: String,
        val description: String = "",
        /** Show notes, markdown. */
        val notes: String = "",
        val image: String? = null,
        val audio: PublishedAudio,
        val publishedAt: Long,
        /** NIP-73 `podcast:item:guid`. An edit keeps it (R0: newest per guid). */
        val guid: String,
    )

    fun newGuid(): String = UUID.randomUUID().toString().lowercase()

    // ── Show key ──

    fun show(s: Show): AudioEventTemplate {
        val tags = mutableListOf(listOf("title", s.title))
        s.image?.takeIf { it.isNotEmpty() }?.let { tags += listOf("image", it) }
        if (s.description.isNotEmpty()) tags += listOf("description", s.description)
        s.websites.filter { it.isNotEmpty() }.forEach { tags += listOf("website", it) }
        val owner = s.owner.lowercase()
        tags += listOf("p", owner, "host")
        s.cohosts.map { it.lowercase() }.filter { it != owner }.forEach { tags += listOf("p", it, "cohost") }
        val id = PodcastId.Show(s.guid)
        tags += listOf("i", id.value)
        tags += listOf("k", id.kind)
        s.categories.filter { it.isNotEmpty() }.forEach { tags += listOf("t", it.lowercase()) }
        s.language?.takeIf { it.isNotEmpty() }?.let { tags += listOf("language", it) }
        tags += listOf("alt", "Podcast: ${s.title}")
        return AudioEventTemplate(PodcastDiscoveryKind.NATIVE_SHOW, "", tags)
    }

    fun episode(e: Episode): AudioEventTemplate {
        val tags = mutableListOf(listOf("title", e.title))
        e.image?.takeIf { it.isNotEmpty() }?.let { tags += listOf("image", it) }
        if (e.description.isNotEmpty()) tags += listOf("description", e.description)
        e.audio.urls.forEach { tags += listOf("audio", it, e.audio.mime) }
        if (e.audio.imeta.isNotEmpty()) tags += e.audio.imeta
        e.audio.duration?.let { tags += listOf("duration", it.toString()) }
        tags += listOf("published_at", e.publishedAt.toString())
        val id = PodcastId.Episode(e.guid)
        tags += listOf("i", id.value)
        tags += listOf("k", id.kind)
        tags += listOf("alt", "Podcast episode: ${e.title}")
        return AudioEventTemplate(PodcastDiscoveryKind.NATIVE_EPISODE, e.notes, tags)
    }

    /**
     * The show's kind 0, so general clients show a name. Its `lud16` is for outside clients only: our payer and RSS
     * bridge never pay a show-signed `lud16` (Tron M1).
     */
    fun profile(s: Show, lud16: String? = null): AudioEventTemplate {
        val body = sortedMapOf("name" to s.title)
        if (s.description.isNotEmpty()) body["about"] = s.description
        s.image?.takeIf { it.isNotEmpty() }?.let { body["picture"] = it }
        s.websites.firstOrNull()?.takeIf { it.isNotEmpty() }?.let { body["website"] = it }
        lud16?.takeIf { it.isNotEmpty() }?.let { body["lud16"] = it }
        val json = buildJsonObject { body.forEach { (k, v) -> put(k, v) } }.toString()
        return AudioEventTemplate(0, json, emptyList())
    }

    /**
     * The show's NIP-65 list: the owner's broadcast relays, so outbox readers find the show. It is public and signed
     * by the show, so it goes through the same filter as the account's own 10002: wss:// only, no LAN, `.local` or
     * tailnet hosts. Callers pass the broadcast relays, never Desktop Vault hosts (Tron 3.3.3 must-fix).
     */
    fun relayList(writeRelays: List<String>): AudioEventTemplate =
        AudioEventTemplate(10002, "", PublicRelayList.tags(ownRelays = emptyList(), read = emptyList(), write = writeRelays))

    /** The show's BUD-03 server list, so readers can find a dead link elsewhere by hash. */
    fun serverList(servers: List<String>): AudioEventTemplate =
        AudioEventTemplate(10063, "", AudioPublishPlan.publicServers(servers).map { listOf("server", it) })

    // ── Owner ──

    /** The owner's authored-podcasts list under both kinds (§1d). Replaceable, so a missing show is a removal. */
    fun ownerLists(shows: List<String>): List<AudioEventTemplate> {
        val tags = unique(shows.map(String::lowercase)).map { listOf("p", it) }
        return PodcastHostClaims.OWNER_LIST_KINDS.map { AudioEventTemplate(it, "", tags) }
    }

    /** The owner list with [show] added, keeping everything already there. */
    fun adding(show: String, to: List<String>): List<String> = unique(to.map(String::lowercase) + show.lowercase())

    private fun unique(xs: List<String>): List<String> = xs.filter { it.isNotEmpty() }.distinct()
}
