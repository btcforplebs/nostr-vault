package com.nostrvault.service.dmrelays

import com.nostrvault.data.local.ProfileRepository
import com.nostrvault.data.model.SavedDMRelays
import com.nostrvault.service.DMRelayBook
import com.nostrvault.service.relayloading.EngineLoads
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Which message relay list wins, when it is due for a check, and how it is saved ([DMRelayBook]). */
class DMRelayBookTest {
    @get:Rule val folder = TemporaryFolder()
    private val pk = "c".repeat(64)
    private val lists = MutableStateFlow<Map<String, List<String>>>(emptyMap())
    private val book = DMRelayBook(lists)
    private val old = listOf("wss://old.example")
    private val new = listOf("wss://new.example")

    @After fun tearDown() = ProfileRepository.resetForTest()

    @Test
    fun `the newest list by its own date wins, in any order`() {
        book.offer(pk, new, 200)
        book.offer(pk, old, 100)
        assertEquals(new, lists.value[pk])
        book.offer(mapOf(pk to DMRelayBook.Found(old, null)))
        assertEquals("one without a date replaced a dated one", new, lists.value[pk])
        book.offer(pk, emptyList(), 300)
        book.offer(pk, old, System.currentTimeMillis() / 1000 + 86_400)
        assertEquals(new, lists.value[pk])
    }

    @Test
    fun `a list without a date is replaced, and remembered`() {
        book.load(mapOf(pk to SavedDMRelays(old)))
        book.offer(pk, new, 1)
        assertEquals(new, lists.value[pk])
        assertEquals(old, book.before(pk))
        // Another one found by the way keeps it; one after a check has settled the matter.
        book.offer(pk, listOf("wss://a.example"), 2)
        assertEquals(old, book.before(pk))
        book.markChecked(pk, 1_000)
        book.offer(pk, new, 3)
        assertTrue(book.before(pk).isEmpty())
    }

    @Test
    fun `a list is due a day after its last check, and only a check renews that`() {
        val day = DMRelayBook.MAX_AGE_SECONDS
        book.offer(pk, new, 100)
        assertTrue(book.needsCheck(pk, 1_000))
        book.markChecked(pk, 1_000)
        assertFalse(book.needsCheck(pk, 1_000 + day - 1))
        assertTrue(book.needsCheck(pk, 1_000 + day))
        assertTrue("the phone's clock was set back", book.needsCheck(pk, 900))
        book.offer(pk, old, 200)
        assertTrue(book.needsCheck(pk, 1_000 + day))
    }

    @Test
    fun `a list that came in before the saved ones were read stays, unless the saved one is newer`() {
        val other = "d".repeat(64)
        book.offer(pk, old, 100)
        book.offer(other, new, 300)
        book.load(mapOf(pk to SavedDMRelays(new, at = 200, checked = 5), other to SavedDMRelays(old)))
        assertEquals(new, lists.value[pk])
        assertEquals(new, lists.value[other])
        assertEquals(old, book.before(other))
        assertEquals(SavedDMRelays(new, 200, 5), book.snapshot()[pk])
    }

    @Test
    fun `old, new and broken entries in the saved file`() = runBlocking {
        ProfileRepository.init(folder.root)
        val file = File(folder.root, "nostrvault_data/dm_relay_lists.json")
        file.writeText("""{"a":["wss://a.example"],"b":{"relays":["wss://b.example"],"at":7,"checked":8,"before":["wss://z.example"]},"c":5}""")
        val saved = mapOf(
            "a" to SavedDMRelays(listOf("wss://a.example")),
            "b" to SavedDMRelays(listOf("wss://b.example"), 7, 8, listOf("wss://z.example")),
        )
        assertEquals(saved, ProfileRepository.loadDMRelayLists())
        ProfileRepository.saveDMRelayLists(saved)
        assertEquals(saved, ProfileRepository.loadDMRelayLists())
    }

    @Test
    fun `the engine's answer carries the list's date`() {
        val dated = EngineLoads.parseLists("""{"$pk":{"write":null,"read":null,"dm":["wss://new.example"],"created_at":0,"dm_created_at":200}}""")!!
        assertEquals(200L, dated.getValue(pk).dmAt)
        assertNull(EngineLoads.parseLists("""{"$pk":{"dm":null,"dm_created_at":0}}""")!!.getValue(pk).dmAt)
    }
}
