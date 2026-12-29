package com.nostrvault.service

import com.nostrvault.ui.screens.settings.listbackup.ListVersionText
import io.mockk.every
import io.mockk.mockk
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Following Backup became part of List backups (Logen 2026-12-22): every copy already on a phone still shows and can
 * be restored, and copies are still saved on their own. iOS twin: FollowListCopiesTests.
 */
class FollowListCopiesTest {
    @get:Rule val tmp = TemporaryFolder()

    private val me = "a".repeat(64)
    private val other = "b".repeat(64)
    private fun person(n: Int) = n.toString(16).padStart(64, '0')
    private val p1 = person(1)
    private val p2 = person(2)
    private val p3 = person(3)
    private lateinit var service: FollowingBackupService

    private fun open() = FollowingBackupService(mockk(relaxed = true) { every { filesDir } returns tmp.root })

    @Before fun setUp() { service = open() }

    private fun file(npub: String = "npub1me") = File(tmp.root, "following_snapshots_$npub.json")

    private fun save(people: List<String>, at: Long?, npub: String = "npub1me") =
        service.maybeCreateSnapshot(people, people.map { listOf("p", it) }, "", at, npub)

    private fun list(at: Long, vararg people: String) = ListVersion("$at", me, 3, at, people.map { listOf("p", it) }, "")

    /** The file as the builds before this one wrote it, its last copy from before `contactListCreatedAt` existed. */
    @Test
    fun `copies from an older build all show and can be restored`() {
        file().writeText("""{
            "snapshots": [
                {"id": "11111111-1111-1111-1111-111111111111", "capturedAt": 1750000000123, "pubkeys": ["$p3"],
                 "pTags": [["p", "$p3"], ["t", "nostr"], ["p", "nobody"]], "contactListContent": "", "contactListCreatedAt": 1749999999},
                {"id": "22222222-2222-2222-2222-222222222222", "capturedAt": 1700000000999, "pubkeys": ["$p1", "$p2"],
                 "pTags": [["p", "$p1", "wss://r", "Ann"], ["p", "$p2"]], "contactListContent": "old"},
                {"id": "33333333-3333-3333-3333-333333333333", "capturedAt": 1600000000000, "pubkeys": ["$p1"],
                 "pTags": [], "contactListContent": ""}
            ]}""")
        val versions = service.snapshotsFor("npub1me").map { FollowListCopies.version(it, me) }
        assertEquals(listOf(1749999999L, 1700000000L, 1600000000L), versions.map { it.createdAt })
        assertEquals(listOf(listOf("p", p3), listOf("t", "nostr")), versions[0].tags)
        assertEquals(listOf(listOf("p", p1, "wss://r", "Ann"), listOf("p", p2)), ListHistory.restored(versions[1], null).first)
        assertEquals(listOf(listOf("p", p1)), versions[2].tags)
        assertTrue(versions.all { it.pubkey == me && it.kind == 3 })
        assertEquals("22222222-2222-2222-2222-222222222222", FollowListCopies.copyId(versions[1]))
        assertNull(FollowListCopies.copyId(list(1, p1)))
    }

    @Test
    fun `the follows row is there when the vault has no versions`() {
        val mutes = ListHistory.Key(10000, "")
        val profile = ListHistory.Key(0, "")
        assertEquals(listOf(FollowListCopies.key), FollowListCopies.keys(emptySet()))
        assertEquals(listOf(profile, FollowListCopies.key, mutes), FollowListCopies.keys(setOf(mutes, profile)))
        assertEquals(listOf(FollowListCopies.key), FollowListCopies.keys(setOf(FollowListCopies.key)))
        assertEquals("Scan your relays for older ones", ListVersionText.rowDetail(emptyList(), 0) { "day $it" })
        assertEquals("2 saved on this device", ListVersionText.rowDetail(emptyList(), 2) { "day $it" })
        assertEquals("1 version, last changed day 7, 2 saved on this device", ListVersionText.rowDetail(listOf(list(7, p1)), 2) { "day $it" })
    }

    @Test
    fun `a changed list is saved and read back by the next launch`() {
        save(listOf(p1), 10)
        save(listOf(p1, p2), 20)
        save(listOf(p2, p1), 30)
        save(emptyList(), 40)
        val next = open()
        assertEquals("no copy for the same people, or for nobody", listOf(listOf(p1, p2), listOf(p1)), next.snapshotsFor("npub1me").map { it.pubkeys })
        assertEquals(30L, next.latestContactListCreatedAt("npub1me"))
        assertEquals("nothing left beside it", listOf(file().name), tmp.root.list()!!.toList())
    }

    @Test
    fun `the feed still saves every list it loads or signs`() {
        for (name in listOf("FeedServiceContactList.kt", "FeedServiceFollow.kt")) {
            assertTrue(name, "followingBackupService.maybeCreateSnapshot(" in File("src/main/java/com/nostrvault/service/$name").readText())
        }
    }

    @Test
    fun `a save that can't be written keeps the copies already there`() {
        save(listOf(p1), 10)
        File(tmp.root, "${file().name}.new").mkdir() // stands in for a full disk
        save(listOf(p1, p2), 20)
        assertEquals(listOf(listOf(p1)), open().snapshotsFor("npub1me").map { it.pubkeys })
    }

    @Test
    fun `deleting never mixes two accounts`() {
        save(listOf(p1), 1)
        save(listOf(p2), 2)
        val first = service.snapshotsFor("npub1me").last().id
        save(listOf(p3), 3, "npub1other")
        service.deleteSnapshot(first, "npub1me")
        assertEquals(listOf(listOf(p2)), open().snapshotsFor("npub1me").map { it.pubkeys })
        assertEquals(listOf(listOf(p3)), open().snapshotsFor("npub1other").map { it.pubkeys })
    }

    @Test
    fun `a copy keeps the hashtags of the list now, a signed version is taken as it is`() {
        save(listOf(p1), 10)
        val copy = FollowListCopies.version(service.snapshotsFor("npub1me").single(), me)
        val now = ListVersion("n", me, 3, 20, listOf(listOf("p", p2), listOf("t", "nostr")), "")
        assertEquals(listOf(listOf("p", p1), listOf("t", "nostr")), FollowListCopies.restoring(copy, now).tags)
        assertEquals(copy, FollowListCopies.restoring(copy, null))
        assertEquals(list(5, p1), FollowListCopies.restoring(list(5, p1), now))
    }

    /** The feed reads other relays than a restore asks, so the newest list can be only on this phone (Tron, #4121). */
    @Test
    fun `a newer list nothing else gave is found`() {
        val old = list(1000, p1)
        val here = list(2000, p1, p2, p3)
        fun newer(current: ListVersion?, known: List<ListVersion> = listOf(old, here)) = FollowListCopies.newerThanFound(known, old, current)
        assertEquals("nothing in the vault or on relays", here, newer(null))
        assertEquals("they only have an older one", here, newer(list(500, p3)))
        assertEquals("newest by date, not by place", here, newer(null, listOf(here, old)))
        assertNull("the newest list was found: the usual line says so", newer(list(3000, p3)))
        assertNull("same people as the list found", newer(list(500, p3, p2, p1)))
        assertNull("same people as the one restored", newer(null, listOf(list(2000, p1))))
        assertNull(newer(null, listOf(old)))
        assertNull(newer(null, emptyList()))
    }

    @Test
    fun `a restore says what it replaces`() {
        val old = list(100, p1)
        val day = { at: Long -> "day $at" }
        assertEquals("This replaces your newer follows, from day 200: 2 follows.", ListVersionText.replaces(list(200, p2, p3), old, day))
        assertEquals("This replaces your follows, from day 50: 2 follows.", ListVersionText.replaces(list(50, p2, p3), old, day))
        assertNull(ListVersionText.replaces(null, old, day))
        assertTrue("vault still keeps" in FollowListCopies.restoredLine(true))
        assertEquals("Restored.", FollowListCopies.restoredLine(false))
    }

    @Test
    fun `a scan takes only the account's own signed follow lists`() {
        fun event(pubkey: String = me, kind: Int = 3, tags: String = """[["p","$p1"],["client","Primal"]]""") =
            """{"id":"e","pubkey":"$pubkey","kind":$kind,"created_at":5,"content":"c","tags":$tags,"sig":"s"}"""
        fun take(event: String, sub: String = "s1", valid: Boolean = true) = FollowListScan.version("""["EVENT","$sub",$event]""", "s1", me) { valid }
        assertEquals(ListVersion("e", me, 3, 5, listOf(listOf("p", p1), listOf("client", "Primal")), "c"), take(event()))
        assertNull(take(event(pubkey = other)))
        assertNull(take(event(kind = 10000)))
        assertNull("nobody on it", take(event(tags = """[["client","Primal"]]""")))
        assertNull("bad signature", take(event(), valid = false))
        assertNull("not what was asked", take(event(), sub = "s2"))
        assertTrue(FollowListScan.isEnd("""["EOSE","s1"]""", "s1"))
        assertTrue(!FollowListScan.isEnd("""["EOSE","s2"]""", "s1"))
    }

    @Test
    fun `a scan says what happened`() {
        assertEquals("No follow lists found.", FollowListCopies.scanSummary(0, 0, 3, 3))
        assertEquals("No follow lists found. 2 of 3 relays didn't answer.", FollowListCopies.scanSummary(0, 0, 1, 3))
        assertEquals("Found 1 follow list, already in your vault.", FollowListCopies.scanSummary(1, 1, 3, 3))
        assertEquals("Found 4 follow lists, 1 already in your vault.", FollowListCopies.scanSummary(4, 1, 3, 3))
        assertEquals("Found 2 follow lists.", FollowListCopies.scanSummary(2, 0, 3, 3))
        assertEquals("There are no relays to ask.", FollowListCopies.scanSummary(0, 0, 0, 0))
    }
}
