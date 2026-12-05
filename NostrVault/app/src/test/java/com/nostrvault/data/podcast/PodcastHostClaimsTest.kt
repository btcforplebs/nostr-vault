package com.nostrvault.data.podcast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Audio hosting plan R0. Twin of web test/podcast-host-claims.test.mjs. */
class PodcastHostClaimsTest {
    private val show = "4".repeat(64)
    private val host = "1".repeat(64)
    private val other = "2".repeat(64)
    private fun list(by: String, kind: Int, at: Long, shows: List<String>, id: String = "${by[0]}$kind$at") =
        PodcastDiscoveryEvent(id, by, at, kind, shows.map { listOf("p", it) }, "")
    private fun meta(vararg hosts: String) =
        PodcastDiscoveryEvent("m", show, 1, 10154, listOf(listOf("title", "X")) + hosts.map { listOf("p", it, "host") }, "")

    @Test
    fun verifiedOnlyByOwnNewestListAndShowNeverHostsItself() {
        val lists = PodcastHostClaims.ownerLists(listOf(list(host, 10064, 1, listOf(show)), list(other, 10164, 1, emptyList())))
        assertEquals(PodcastHostClaims.Claims(listOf(host), listOf(other)), PodcastHostClaims.claims(meta(host, other, show), lists))
        assertEquals(PodcastHostClaims.Claims(emptyList(), listOf(host)), PodcastHostClaims.claims(meta(host), emptyMap()))
    }

    @Test
    fun newestAcrossBothKindsWinsAndSameSecondGoesToLowerId() {
        fun hosts(vararg l: PodcastDiscoveryEvent) = PodcastHostClaims.claims(meta(host), PodcastHostClaims.ownerLists(l.toList())).hosts
        assertEquals(listOf(host), hosts(list(host, 10164, 2, listOf(show)), list(host, 10064, 1, emptyList())))
        assertEquals(emptyList<String>(), hosts(list(host, 10164, 1, listOf(show)), list(host, 10064, 2, emptyList())))
        assertEquals(emptyList<String>(), hosts(list(host, 10164, 1, listOf(show), "b"), list(host, 10064, 1, emptyList(), "a")))
    }

    @Test
    fun upperCaseKeysMatchAndOtherKindsAreIgnored() {
        val lists = PodcastHostClaims.ownerLists(listOf(list(host, 10064, 1, listOf(show.uppercase())), list(host, 10000, 9, emptyList())))
        assertEquals(listOf(host), PodcastHostClaims.claims(meta(host.uppercase()), lists).hosts)
    }

    @Test
    fun newest54PerShowAndItemGuid() {
        fun ep(id: String, at: Long, guid: String?, by: String = show) =
            PodcastDiscoveryEvent(id, by, at, 54, listOfNotNull(guid?.let { listOf("i", "podcast:item:guid:$it") }), "")
        assertEquals("u", PodcastHostClaims.itemGuid(ep("x", 1, "u")))
        assertNull(PodcastHostClaims.itemGuid(ep("x", 1, null)))
        assertEquals("id:x", PodcastHostClaims.episodeKey(ep("x", 1, null)))
        assertEquals(
            listOf("b", "c", "d", "e"),
            PodcastHostClaims.newestPerGuid(listOf(ep("a", 1, "u"), ep("b", 2, "u"), ep("c", 1, "v"), ep("d", 1, "u", other), ep("e", 1, null))).map { it.id },
        )
    }
}
