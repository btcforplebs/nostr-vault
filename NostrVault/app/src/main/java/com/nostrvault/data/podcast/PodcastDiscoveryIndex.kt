package com.nostrvault.data.podcast

import com.nostrvault.data.model.WebGate

/**
 * What discovery judges people by: the one WoT gate's [web] plus the
 * account's [blocked] keys. iOS judges blocks inside `WebGate`; Android drops
 * them before the gate (see [WebGate]), so they travel next to it here.
 */
data class PodcastGate(
    val web: WebGate.Web,
    val blocked: Set<String> = emptySet(),
) {
    fun isBlocked(person: String): Boolean = person.lowercase() in blocked
}

/**
 * Builds "shows your follows and Hop 2 talk about" from Nostr events alone
 * (B5, design §6 + §11; Logen 2026-11-25: Nostr only, no directory, no
 * fountain.fm page reads; 2026-12-01: follows plus Hop 2).
 *
 * Events go in raw; every person is judged by the one WoT gate when the
 * result is built, so a web change re-sorts without a refetch:
 * - INSIDE (you, follows, vouched hop 2) counts as [PodcastDiscoveryRing.WEB];
 * - LOOSE (one hop past your web) counts as [PodcastDiscoveryRing.CIRCLE],
 *   and circle-only rows are rationed with [WebGate.capLoose];
 * - OUTSIDE and blocked count for nothing.
 *
 * Sources, in the design's order: kind 10054 `url` items (RSS) and `p` items
 * (NIP-F4 shows); NIP-F4 10154 + 54 and podstr 30054 (audio on Nostr); `r`
 * tags and links that look like RSS; Fountain-style kind 1 notes with NIP-73
 * `i` tags, minus boost bots ([PodcastSpamFilter]).
 * Apple twin: PodcastDiscoveryIndex.swift.
 */
class PodcastDiscoveryIndex {
    /** Replaceable lists, newest per author. */
    private val favorites = HashMap<String, PodcastDiscoveryEvent>()
    private val showMeta = HashMap<String, PodcastDiscoveryEvent>()
    /** podstr episodes, newest per author + `d`. */
    private val podstr = HashMap<String, PodcastDiscoveryEvent>()
    /** Notes by id; NIP-F4 episodes newest per show + item guid ([PodcastHostClaims.episodeKey]). */
    private val others = LinkedHashMap<String, PodcastDiscoveryEvent>()
    /** Hosts' own lists of shows (10064/10164), newest per author across both kinds. */
    private val ownerLists = HashMap<String, PodcastDiscoveryEvent>()
    /** Podcast zap receipts (9735) by id, for [PodcastBoosts]; the booster's request inside is checked there. */
    private val receipts = LinkedHashMap<String, PodcastDiscoveryEvent>()

    val eventCount: Int get() = favorites.size + showMeta.size + podstr.size + others.size + ownerLists.size + receipts.size

    /** Hosts a held 10154 names whose own lists aren't held yet: the hosts to ask relays about. */
    fun hostsToCheck(): List<String> =
        showMeta.values.flatMap(PodcastHostClaims::namedHosts).distinct().filter { it !in ownerLists }

    fun ingest(events: Iterable<PodcastDiscoveryEvent>) {
        for (e in events) ingest(e)
    }

    fun ingest(e: PodcastDiscoveryEvent) {
        val author = e.pubkey.lowercase()
        when (e.kind) {
            PodcastDiscoveryKind.FAVORITES -> keepNewest(favorites, author, e)
            PodcastDiscoveryKind.NATIVE_SHOW -> keepNewest(showMeta, author, e)
            PodcastDiscoveryKind.PODSTR_EPISODE -> {
                if (e.firstTag("audio") == null) return
                keepNewest(podstr, author + ":" + (e.value("d") ?: ""), e)
            }
            PodcastDiscoveryKind.NATIVE_EPISODE -> {
                if (e.firstTag("audio") == null) return
                val k = PodcastHostClaims.episodeKey(e)
                if (PodcastHostClaims.isNewer(e, others[k])) others[k] = e
            }
            PodcastHostClaims.AUTHORED_PODCASTS, PodcastHostClaims.AUTHORED_PODCASTS_ALT -> PodcastHostClaims.keep(ownerLists, e)
            PodcastDiscoveryKind.NOTE -> {
                if (PodcastSpamFilter.isSpam(e)) return
                others[e.id] = e
            }
            PodcastBoosts.RECEIPT_KIND -> receipts[e.id] = e
        }
    }

    private fun keepNewest(map: HashMap<String, PodcastDiscoveryEvent>, key: String, e: PodcastDiscoveryEvent) {
        val old = map[key]
        if (old != null && (old.createdAt > e.createdAt || (old.createdAt == e.createdAt && old.id <= e.id))) return
        map[key] = e
    }

    // ---- Result

    /**
     * "Boosted by people you follow" from what is held ([PodcastBoosts]).
     * [verify] checks each receipt's 9734 signature.
     */
    fun boosted(
        gate: PodcastGate,
        follows: Set<String>,
        now: Long = System.currentTimeMillis() / 1000,
        verify: (String) -> Boolean = { com.nostrvault.relay.VerifiedEvents.verify(it) },
    ): List<PodcastBoostRow> =
        PodcastBoosts.rows(receipts.values, others.values.filter { it.kind == PodcastDiscoveryKind.NOTE }, follows, gate, now, verify = verify)

    fun result(gate: PodcastGate): PodcastDiscoveryResult {
        val memo = HashMap<String, PodcastDiscoveryRing?>()
        fun ring(person: String): PodcastDiscoveryRing? {
            val key = person.lowercase()
            if (memo.containsKey(key)) return memo[key]
            val r = if (gate.isBlocked(key)) null
            else ring(WebGate.judge(key, gate.web, WebGate.Reach.WEB_AND_LOOSE))
            memo[key] = r
            return r
        }
        fun ring(e: PodcastDiscoveryEvent) = ring(e.pubkey)
        val claims = HashMap<String, PodcastHostClaims.Claims>()
        fun claimsOf(show: String) = claims.getOrPut(show) { PodcastHostClaims.claims(showMeta[show], ownerLists) }

        val feeds = LinkedHashMap<String, DiscoveredPodcastFeed>()
        val shows = LinkedHashMap<String, DiscoveredNostrShow>()
        val mentions = LinkedHashMap<String, PodcastMention>()

        fun addFeed(url: String, source: DiscoveredPodcastFeed.Source, e: PodcastDiscoveryEvent, r: PodcastDiscoveryRing) {
            val f = feeds[url] ?: DiscoveredPodcastFeed(url)
            feeds[url] = f.copy(sources = f.sources + source, people = f.people.add(e.pubkey, r, e.createdAt))
        }

        // 10054: RSS urls and NIP-F4 shows people chose.
        for (e in favorites.values) {
            val r = ring(e) ?: continue
            for (tag in e.tags) {
                if (tag.size < 2) continue
                when (tag[0]) {
                    "url" -> (PodcastFeedLink.feedUrl(tag[1]) ?: httpUrl(tag[1]))
                        ?.let { addFeed(it, DiscoveredPodcastFeed.Source.FAVORITES, e, r) }
                    "p" -> {
                        val show = tag[1].lowercase()
                        if (!isHexKey(show) || gate.isBlocked(show)) continue
                        val s = shows[show] ?: DiscoveredNostrShow(show)
                        shows[show] = s.copy(people = s.people.add(e.pubkey, r, e.createdAt))
                    }
                }
            }
        }

        // NIP-F4 episodes (signed by the show) and podstr episodes (signed by
        // the podcaster): a row when the signer passes the gate or someone who
        // does listed the show.
        for (e in others.values.filter { it.kind != PodcastDiscoveryKind.NOTE } + podstr.values) {
            val author = e.pubkey.lowercase()
            if (gate.isBlocked(author)) continue
            val ep = episode(e) ?: continue
            val r = ring(e)
            val hostRing = claimsOf(author).hosts.mapNotNull { ring(it) }.maxOrNull()
            if (r == null && hostRing == null && shows[author] == null) continue
            var s = shows[author] ?: DiscoveredNostrShow(author)
            listOfNotNull(r, hostRing).maxOrNull()?.let { s = s.copy(people = s.people.add(author, it, e.createdAt)) }
            shows[author] = s.copy(episodes = s.episodes + ep)
            if (r != null) for (u in PodcastFeedLink.feedUrls(e)) addFeed(u, DiscoveredPodcastFeed.Source.LINK, e, r)
        }

        // NIP-F4 show metadata, for shows already in, or whose key or a host passes the gate.
        for ((author, e) in showMeta) {
            if (gate.isBlocked(author)) continue
            val (hosts, claimed) = claimsOf(author)
            val best = (listOf(ring(e)) + hosts.map { ring(it) }).filterNotNull().maxOrNull()
            if (shows[author] == null && best == null) continue
            var s = (shows[author] ?: DiscoveredNostrShow(author)).copy(
                title = e.value("title") ?: e.value("name"),
                summary = e.value("description") ?: e.content.ifEmpty { null },
                imageUrl = e.value("image"),
                website = e.value("website"),
                hosts = hosts,
                claimedHosts = claimed.filterNot { gate.isBlocked(it) },
            )
            if (best != null) s = s.copy(people = s.people.add(author, best, e.createdAt))
            shows[author] = s
        }

        // Fountain-style notes: NIP-73 mentions and RSS links.
        for (e in others.values) {
            if (e.kind != PodcastDiscoveryKind.NOTE) continue
            val r = ring(e) ?: continue
            val ids = PodcastId.allInTags(e.tags)
            // A note with a made-up GUID is bot output as a whole.
            if (ids.any { PodcastSpamFilter.isFakeGuid(it.first.guid) }) continue
            for (u in PodcastFeedLink.feedUrls(e)) addFeed(u, DiscoveredPodcastFeed.Source.LINK, e, r)
            val showId = ids.firstOrNull { it.first is PodcastId.Show }
            val episodes = ids.filter { it.first is PodcastId.Episode }
            val named = episodes.ifEmpty { listOfNotNull(showId) }
            for ((id, hint) in named) {
                var m = mentions[id.value] ?: PodcastMention(id)
                if (id != showId?.first && m.showId == null) m = m.copy(showId = showId?.first)
                if (m.hint == null) m = m.copy(hint = hint)
                m = m.copy(
                    people = m.people.add(e.pubkey, r, e.createdAt),
                    noteIds = if (e.id in m.noteIds) m.noteIds else m.noteIds + e.id,
                )
                mentions[id.value] = m
            }
        }

        return PodcastDiscoveryResult(
            feeds = ranked(feeds.values.toList()) { it.people },
            shows = ranked(
                shows.values
                    .map { s -> s.copy(episodes = s.episodes.sortedByDescending { it.published }) }
                    .filter { it.episodes.isNotEmpty() || it.people.count > 0 },
            ) { it.people },
            mentions = ranked(mentions.values.toList()) { it.people },
        )
    }

    companion object {
        fun ring(v: WebGate.Verdict): PodcastDiscoveryRing? = when (v) {
            WebGate.Verdict.INSIDE -> PodcastDiscoveryRing.WEB
            WebGate.Verdict.LOOSE -> PodcastDiscoveryRing.CIRCLE
            WebGate.Verdict.OUTSIDE -> null
        }

        /** Web rows first, then more people, then newest; circle-only rows rationed ([WebGate.capLoose]). */
        fun <T> ranked(rows: List<T>, people: (T) -> PodcastDiscoveryPeople): List<T> {
            val sorted = rows.sortedWith(
                compareByDescending<T> { people(it).ring }
                    .thenByDescending { people(it).count }
                    .thenByDescending { people(it).latest },
            )
            return WebGate.capLoose(
                sorted,
                verdict = { if (people(it).ring == PodcastDiscoveryRing.WEB) WebGate.Verdict.INSIDE else WebGate.Verdict.LOOSE },
                author = { people(it).pubkeys.firstOrNull() ?: "" },
                isReply = { false },
            )
        }

        fun episode(e: PodcastDiscoveryEvent): NostrPodcastEpisode? {
            val audio = e.firstTag("audio") ?: return null
            val url = httpUrl(audio[1]) ?: return null
            val published = e.value("published_at")?.toLongOrNull()
                ?: e.value("pubdate")?.let { PodcastFeedParser.date(it) }
                ?: e.createdAt
            return NostrPodcastEpisode(
                eventId = e.id, kind = e.kind, pubkey = e.pubkey.lowercase(),
                title = e.value("title") ?: "",
                summary = e.value("description") ?: e.content.ifEmpty { null },
                audioUrl = url,
                mimeType = audio.getOrNull(2)?.takeIf { it.isNotEmpty() },
                byteSize = audio.getOrNull(3)?.toLongOrNull(),
                duration = e.value("duration")?.let { PodcastFeedParser.seconds(it) },
                published = published,
                imageUrl = e.value("image"),
                podcastIds = PodcastId.allInTags(e.tags).map { it.first },
                dTag = if (e.kind == PodcastDiscoveryKind.PODSTR_EPISODE) e.value("d") else null,
            )
        }

        /** Hosts a 10154 names, verified or not ([PodcastHostClaims.claims] splits them). */
        fun hosts(meta: PodcastDiscoveryEvent?): List<String> = PodcastHostClaims.namedHosts(meta)

        fun httpUrl(s: String): String? {
            val t = s.trim()
            val uri = runCatching { java.net.URI(t) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase()
            if (scheme != "https" && scheme != "http") return null
            return if (uri.host.isNullOrEmpty()) null else t
        }

        fun isHexKey(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }
    }
}
