package com.nostrvault.relay

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** V-D11/V-D13: a Vault read names the store version it last read, and an unchanged store answers nothing. */
class VaultStoreReadSinceTest {
    private val f = listOf("""{"kinds":[1],"limit":5}""")

    @Test fun `the request names the version it last read`() {
        assertEquals(
            """{"filters":[{"kinds":[1],"limit":5}],"if_not":"0xa.3.0xb.1.ff"}""",
            VaultStoreRead.request(f, "0xa.3.0xb.1.ff"),
        )
        assertEquals("""{"filters":[{"kinds":[1],"limit":5}]}""", VaultStoreRead.request(f))
    }

    @Test fun `an unchanged answer has no rows and keeps its version`() {
        val p = VaultStoreRead.parse("""{"events":[],"version":"v1","unchanged":true}""")!!
        assertTrue(p.unchanged)
        assertEquals("v1", p.version)
        assertTrue(p.events.isEmpty())
    }

    @Test fun `a whole answer carries its version`() {
        val p = VaultStoreRead.parse("""{"events":[{"id":"a","created_at":1}],"version":"v2"}""")!!
        assertFalse(p.unchanged)
        assertEquals("v2", p.version)
        assertEquals(1, p.events.size)
    }

    @Test fun `an engine that knows no versions always reads whole`() {
        val p = VaultStoreRead.parse("""{"events":[]}""")!!
        assertNull(p.version)
        assertFalse(p.unchanged)
        // "unchanged" without a version is not trusted.
        assertFalse(VaultStoreRead.parse("""{"events":[],"unchanged":true}""")!!.unchanged)
    }

    @Test fun `a version counts only for the filters it answered`() {
        val since = VaultStoreRead.Since()
        val key = VaultStoreRead.request(f)
        assertNull(since.versionFor(key))
        since.answered(key, "v1")
        assertEquals("v1", since.versionFor(key))
        assertNull(since.versionFor(VaultStoreRead.request(listOf("""{"kinds":[7]}"""))))
    }

    @Test fun `forgetting makes the next read whole`() {
        val since = VaultStoreRead.Since()
        val key = VaultStoreRead.request(f)
        since.answered(key, "v1")
        since.forget()
        assertNull(since.versionFor(key))
    }

    @Test fun `an answer without a version leaves nothing to skip on`() {
        val since = VaultStoreRead.Since()
        val key = VaultStoreRead.request(f)
        since.answered(key, null)
        assertNull(since.versionFor(key))
    }
}
