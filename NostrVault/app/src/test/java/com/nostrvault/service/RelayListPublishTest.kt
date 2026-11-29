package com.nostrvault.service

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A Relays Save whose sign fails reports it, so the list stays held and the page says why. */
class RelayListPublishTest {
    private val event = NostrEvent("id", "pk", 1, 10002, emptyList(), "", "sig")

    @Test fun `a signed list is posted and reported as published`() = runBlocking {
        val posted = mutableListOf<NostrEvent>()
        assertNull(RelayListPublish.signThenPost({ event }, { posted += it }))
        assertEquals(listOf(event), posted)
    }

    @Test fun `a bunker that throws is not published, with its reason`() = runBlocking {
        val posted = mutableListOf<NostrEvent>()
        val why = RelayListPublish.signThenPost({ throw IllegalStateException("NIP-46 remote signer failed") }, { posted += it })
        assertEquals("your signer didn't sign it (NIP-46 remote signer failed)", why)
        assertTrue(posted.isEmpty())
    }

    @Test fun `a signer that gives nothing back is not published`() = runBlocking {
        val posted = mutableListOf<NostrEvent>()
        assertEquals("your signer didn't sign it", RelayListPublish.signThenPost({ null }, { posted += it }))
        assertTrue(posted.isEmpty())
    }

    @Test fun `the Relays Save publishers sign through signThenPost, not signAndPost`() {
        val src = java.io.File("src/main/java/com/nostrvault/service/nostr/NostrServiceListPublishing.kt").readText()
        for (fn in listOf("fun NostrService.publishOwnerRelayListTagsImpl", "fun NostrService.signDMRelayList")) {
            val body = src.substringAfter(fn).substringBefore("\n    }\n")
            assertTrue("$fn must use signThenPost", "RelayListPublish.signThenPost(" in body)
            assertTrue("$fn must not use signAndPost", "signAndPost(" !in body)
        }
    }
}
