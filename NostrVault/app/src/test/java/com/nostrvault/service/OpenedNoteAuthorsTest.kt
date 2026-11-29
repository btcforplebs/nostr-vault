package com.nostrvault.service

import com.nostrvault.data.model.QuoteRef
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A note opened by nevent that its hint and our relays don't have (Logen
 * 97b6186e, 2026-11-29): Kitty_Kawasaki's note, hinted at poster.place, held
 * only by relay.bnos.space and soloco.nl, the 1st and 3rd of the author's
 * write relays; the 2nd is the author's own ws://localhost:4869.
 */
class OpenedNoteAuthorsTest {
    private val nevent = "nevent1qgsx9rmlmwyvmhg5wfhwftwtngdvm23ttl38699v7a8mly77ln4zdjcprpmhxue69uhhqmmnw3jhytnsd3skxef0wfjkccteqqsfdzvfpw89xj0ve4agerv82hcvnarhm6xtvv74wpv40v8mj4up50gf3pe4v"
    private val id = "9689890b8e5349eccd7a8c8d8755f0c9f477de8cb633d5705957b0fb95781a3d"
    private val author = "628f7fdb88cddd14726ee4adcb9a1acdaa2b5fe27d14acf74fbf93defcea26cb"
    // The JNI bech32 decoder isn't loaded in unit tests: the pointer this nevent decodes to.
    private val decode: (String) -> QuoteRef.EventPointer? = { if (it == nevent) QuoteRef.EventPointer(id, author) else null }
    private val kittyWrite = listOf(
        "wss://relay.bnos.space/", "ws://localhost:4869/", "wss://soloco.nl/", "wss://nostr.twinkle.lol/",
        "wss://nostr.data.haus/", "wss://relay.noswhere.com/", "wss://purplepag.es/",
    )

    @After fun tearDown() = OpenedNoteAuthors.clear()

    @Test
    fun pastedOrLinkedNeventKeepsItsAuthor() {
        assertNull(OpenedNoteAuthors.authorOf(id))
        OpenedNoteAuthors.rememberNevent("nostr:$nevent", decode)
        assertEquals(author, OpenedNoteAuthors.authorOf(id))
        OpenedNoteAuthors.rememberNevent("note1xyz", decode)
        OpenedNoteAuthors.rememberNevent("npub1xyz", decode)
        assertEquals(author, OpenedNoteAuthors.authorOf(id))
    }

    @Test
    fun lookupAsksTheHoldersFirstAndNeverLocalhost() {
        val first = authorRelaysToAsk(kittyWrite, wide = false)
        assertEquals(listOf("wss://relay.bnos.space/", "wss://soloco.nl/", "wss://nostr.twinkle.lol/"), first)
        val wide = authorRelaysToAsk(kittyWrite, wide = true)
        assertEquals(6, wide.size)
        assertTrue(wide.none { it.startsWith("ws://") })
    }

    @Test
    fun othersListsDropLoopbackLanAndPlainWs() {
        assertEquals(
            listOf("wss://relay.bnos.space"),
            publicRelays(listOf("ws://localhost:4869", "wss://127.0.0.1:7777", "wss://192.168.1.4", "wss://box.local", "ws://relay.example.com", "wss://relay.bnos.space")),
        )
    }
}
