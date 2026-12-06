package com.nostrvault.data.podcast

import com.nostrvault.data.model.WebGate
import com.nostrvault.data.model.groups.Bech32Tlv
import com.nostrvault.ui.screens.podcasts.PodcastBoostTiles
import com.nostrvault.ui.screens.podcasts.PodcastsPageFilter
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * "Boosted by people you follow" (NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md):
 * receipt checks, the note <-> receipt join, ranking and local resolve.
 * Web twin: web-vault/test/podcast-boosts.test.mjs.
 */
class PodcastBoostsTest {
    private fun key(c: Char) = c.toString().repeat(64)
    private val me = key('0')
    private val henrik = key('1')
    private val ana = key('2')
    private val stranger = key('3')
    private val blocked = key('5')
    private val fountain = key('f')
    private val payee = key('e')
    private val gate = PodcastGate(WebGate.Web(own = setOf(me), web = setOf(henrik, ana, blocked)), setOf(blocked))
    private val follows = setOf(henrik, ana, blocked)
    private val now = 100L * 86_400
    private val ok: (String) -> Boolean = { true }
    /** A verifier that refuses the request's signature. */
    private val badSig: (String) -> Boolean = { false }

    private var serial = 0
    private fun id() = "%064x".format(++serial)

    private fun podTags(episode: String = "ep-1", show: String? = "show-1") = buildList {
        add(listOf("i", "podcast:item:guid:$episode", "https://fountain.fm/episode/x"))
        add(listOf("k", "podcast:item:guid"))
        if (show != null) { add(listOf("i", "podcast:guid:$show", "https://fountain.fm/show/y")); add(listOf("k", "podcast:guid")) }
    }

    private fun receipt(
        booster: String,
        named: String = booster,
        msat: Long = 200_000,
        bolt11: String = "lnbc2u1pxyz",
        at: Long = now - 100,
        reqTags: List<List<String>> = podTags(),
        tags: List<List<String>> = podTags(),
        reqPayee: String = payee,
        message: String = "",
    ): PodcastDiscoveryEvent {
        val req = buildJsonObject {
            put("id", id()); put("pubkey", booster); put("created_at", at); put("kind", 9734)
            put("content", message); put("sig", "00")
            put("tags", JsonArray((reqTags + listOf(listOf("p", reqPayee), listOf("amount", msat.toString())))
                .map { t -> JsonArray(t.map { JsonPrimitive(it) }) }))
        }
        return PodcastDiscoveryEvent(id(), fountain, at + 1, 9735,
            tags + listOf(listOf("p", payee), listOf("P", named), listOf("bolt11", bolt11), listOf("description", req.toString())), "")
    }

    private fun note(by: String, content: String, at: Long = now - 50, tags: List<List<String>> = podTags()) =
        PodcastDiscoveryEvent(id(), by, at, 1, tags, content)

    private fun nevent(hexId: String): String {
        val bytes = byteArrayOf(0, 32) + hexId.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        return Bech32Tlv.encode("nevent", bytes)
    }

    private fun rows(receipts: List<PodcastDiscoveryEvent> = emptyList(), notes: List<PodcastDiscoveryEvent> = emptyList(), verify: (String) -> Boolean = ok) =
        PodcastBoosts.rows(receipts, notes, follows, gate, now, verify = verify)

    @Test
    fun aGoodReceiptCountsWithItsSats() {
        val b = PodcastBoosts.receipt(receipt(henrik), ok)
        assertNotNull(b)
        assertEquals(henrik, b!!.booster)
        assertEquals(200L, b.sats)
    }

    @Test
    fun receiptsThatDoNotHoldUpAreDropped() {
        assertNull("bad 9734 signature", PodcastBoosts.receipt(receipt(henrik), badSig))
        assertNull("P is not the request's signer", PodcastBoosts.receipt(receipt(stranger, named = henrik), ok))
        assertNull("payee differs", PodcastBoosts.receipt(receipt(henrik, reqPayee = key('d')), ok))
        assertNull("invoice charges another amount", PodcastBoosts.receipt(receipt(henrik, bolt11 = "lnbc5u1pxyz"), ok))
        assertNull("receipt names an episode the request didn't", PodcastBoosts.receipt(receipt(henrik, reqTags = podTags("other")), ok))
        assertNull("no podcast ids", PodcastBoosts.receipt(receipt(henrik, tags = emptyList(), reqTags = emptyList()), ok))
    }

    @Test
    fun urlStyleItemGuidsStayOpaque() {
        val g = "https://bowlafterbowl.com/episodes/episode-470/"
        val r = rows(listOf(receipt(henrik, tags = podTags(g), reqTags = podTags(g))))
        assertEquals(PodcastId.Episode(g), r.single().podcastId)
    }

    @Test
    fun onlyFollowsInsideTheGateAndInsideTheWindowCount() {
        val r = rows(
            listOf(receipt(stranger), receipt(blocked), receipt(henrik, at = now - 31 * 86_400)),
            listOf(note(stranger, "hi"), note(blocked, "hi")),
        )
        assertTrue(r.isEmpty())
    }

    @Test
    fun aNoteJoinsItsReceiptAndAddsOnlyItsMessage() {
        val rc = receipt(henrik)
        val n = note(henrik, "Some good takes https://fountain.fm/episode/x nostr:${nevent(rc.id)}")
        val r = rows(listOf(rc), listOf(n))
        val row = r.single()
        assertEquals(listOf(henrik), row.boosters)
        assertEquals("one boost, not two", 200L, row.sats)
        assertEquals(listOf(PodcastBoostMessage(henrik, "Some good takes")), row.messages)
        assertEquals(PodcastId.Show("show-1"), row.showId)
    }

    @Test
    fun aNoteWithoutAReceiptIsABoostWithNoSats() {
        val row = rows(notes = listOf(note(ana, "⚡ 500 sats to Smokestacks"))).single()
        assertEquals(listOf(ana), row.boosters)
        assertEquals(0L, row.sats)
    }

    @Test
    fun moreBoostersRankFirstThenSatsThenNewest() {
        val r = rows(
            listOf(
                receipt(henrik, tags = podTags("a"), reqTags = podTags("a"), msat = 1_000_000, bolt11 = "lnbc10u1x"),
                receipt(henrik, tags = podTags("b"), reqTags = podTags("b")),
                receipt(ana, tags = podTags("b"), reqTags = podTags("b")),
                receipt(ana, tags = podTags("c"), reqTags = podTags("c"), msat = 1_000_000, bolt11 = "lnbc10u1x", at = now - 10),
            ),
        )
        assertEquals(listOf("b", "c", "a"), r.map { it.podcastId.guid })
        assertEquals(400L, r[0].sats)
    }

    @Test
    fun theLineNamesTheFirstBoosterAndCountsTheRest() {
        val names = mapOf(henrik to "Henrik")
        assertEquals("Boosted by Henrik", PodcastBoosts.line(listOf(henrik)) { names[it] })
        assertEquals("Boosted by Henrik + 2", PodcastBoosts.line(listOf(henrik, ana, stranger)) { names[it] })
        assertEquals("Boosted by someone", PodcastBoosts.line(listOf(ana)) { names[it] })
    }

    @Test
    fun referencesDecodeNeventAndNote() {
        val hex = "ab".repeat(32)
        val note = Bech32Tlv.encode("note", hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        assertEquals(listOf(hex, hex), PodcastBoosts.referencedIds("x nostr:${nevent(hex)} y nostr:$note"))
        assertEquals("hello world", PodcastBoosts.clean(" hello\n https://a.b/c nostr:nevent1qqq world "))
    }

    @Test
    fun indexKeepsReceiptsAndBuildsTheRow() {
        val index = PodcastDiscoveryIndex()
        index.ingest(listOf(receipt(henrik), note(ana, "nice")))
        assertEquals("newest booster first", listOf(listOf(ana, henrik)), index.boosted(gate, follows, now, ok).map { it.boosters })
    }

    @Test
    fun receiptsAreAskedByBoosterOnTheFollowsRelays() {
        val jobs = PodcastDiscovery.firstRound(listOf(henrik), listOf("wss://read"), mapOf("wss://out" to listOf(henrik)), now)
        val receiptJobs = jobs.filter { it.first.contains("[9735]") }
        assertEquals(listOf(listOf("wss://read"), listOf("wss://out")), receiptJobs.map { it.second })
        assertEquals(
            "{\"kinds\":[9735],\"#P\":[\"$henrik\"],\"#k\":[\"podcast:item:guid\",\"podcast:guid\"],\"since\":${now - 30 * 86_400},\"limit\":500}",
            receiptJobs[0].first,
        )
        assertTrue("never asks hop 2 for receipts", jobs.none { it.first.contains("[9735]") && !it.first.contains("#P") })
    }

    // ---- Local resolve

    private val feedUrl = "https://feeds.example.com/show.xml"

    @Test
    fun aKnownFeedResolvesByUrlGuidThenToTheItemOnceLoaded() {
        val showGuid = PodcastId.feedGuid(feedUrl)
        val row = PodcastBoostRow(PodcastId.Episode("ep-1"), PodcastId.Show(showGuid), boosters = listOf(henrik))
        val byGuid = PodcastBoostTiles.feedsByGuid(listOf(feedUrl)) { null }
        val loading = PodcastBoostTiles.tile(row, byGuid, emptyMap(), { null })
        assertEquals(com.nostrvault.data.podcast.PodcastShowRef.Feed(feedUrl), loading.show)
        assertNull(loading.episode)
        val feed = PodcastFeed(feedUrl = feedUrl, title = "Show", imageUrl = "https://img/x.jpg",
            episodes = listOf(PodcastEpisode("The one", guid = "ep-1", enclosureUrl = "https://a/1.mp3")))
        val loaded = PodcastBoostTiles.tile(row, byGuid, emptyMap(), { feed })
        assertEquals("The one", loaded.episode?.title)
        assertEquals("https://img/x.jpg", loaded.art)
    }

    @Test
    fun aDeclaredGuidResolvesToo() {
        val feed = PodcastFeed(feedUrl = feedUrl, title = "Show", declaredGuid = "declared")
        val byGuid = PodcastBoostTiles.feedsByGuid(listOf(feedUrl)) { feed }
        val tile = PodcastBoostTiles.tile(PodcastBoostRow(PodcastId.Show("declared")), byGuid, emptyMap(), { feed })
        assertEquals("Show", tile.title)
    }

    @Test
    fun aNostrEpisodeResolvesByItsItemGuid() {
        val show = DiscoveredNostrShow(key('4'), title = "Nostr show", episodes = listOf(
            NostrPodcastEpisode("e1", 54, key('4'), "Nostr ep", audioUrl = "https://a/n.mp3", published = 1, podcastIds = listOf(PodcastId.Episode("ep-n"))),
        ))
        val tile = PodcastBoostTiles.tile(PodcastBoostRow(PodcastId.Episode("ep-n")), emptyMap(), PodcastBoostTiles.nostrEpisodesByGuid(listOf(show)), { null })
        assertEquals("Nostr ep", tile.episode?.title)
    }

    @Test
    fun anUnresolvedBoostIsATextTileWithTheBoostersWordsAndATapOnlyLink() {
        val row = PodcastBoostRow(PodcastId.Episode("x"), hint = "https://fountain.fm/episode/x",
            messages = listOf(PodcastBoostMessage(henrik, "Great one")))
        val t = PodcastBoostTiles.tile(row, emptyMap(), emptyMap(), { null })
        assertTrue(t.isText)
        assertEquals("Great one", t.title)
        assertEquals("https://fountain.fm/episode/x", t.link)
        val bare = PodcastBoostTiles.tile(PodcastBoostRow(PodcastId.Episode("y"), hint = "https://fountain.fm/track/y"), emptyMap(), emptyMap(), { null })
        assertEquals("Song on fountain.fm", bare.title)
        // A known feed that failed to load falls back to text too.
        val showGuid = PodcastId.feedGuid(feedUrl)
        val failed = PodcastBoostTiles.tile(PodcastBoostRow(PodcastId.Show(showGuid)), mapOf(showGuid to feedUrl), emptyMap(), { null }, { true })
        assertTrue(failed.isText)
    }

    @Test
    fun theShelfIsSearchedAndCapped() {
        val boosted = (1..15).map { PodcastBoostRow(PodcastId.Episode("e$it"), boosters = listOf(henrik), messages = listOf(PodcastBoostMessage(henrik, "words $it"))) }
        val found = PodcastDiscoveryResult(boosted = boosted)
        val all = PodcastsPageFilter.build(emptyList(), found, { null }, "")
        assertEquals(15, all.boosted.total)
        assertEquals(PodcastsPageFilter.BOOSTED_CAP, all.boosted.rows.size)
        val hit = PodcastsPageFilter.build(emptyList(), found, { null }, "words 7")
        assertEquals(listOf("words 7"), hit.boosted.rows.map { it.title })
        val byName = PodcastsPageFilter.build(emptyList(), found, { null }, "henrik", names = { if (it == henrik) "Henrik" else null })
        assertEquals(15, byName.boosted.total)
        assertTrue(!all.discoveryEmpty)
    }
}
