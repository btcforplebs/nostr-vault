package com.nostrvault.service

import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OwnRepostsTest {
    private val me = "a".repeat(64)
    private val other = "b".repeat(64)
    private val note1 = "1".repeat(64)
    private val note2 = "2".repeat(64)
    private val note3 = "3".repeat(64)

    private fun ev(id: String, kind: Int, pubkey: String, vararg tags: List<String>) = buildJsonObject {
        put("id", id); put("kind", kind); put("pubkey", pubkey)
        put("tags", JsonArray(tags.map { t -> JsonArray(t.map(::JsonPrimitive)) }))
    }

    @Test fun ownKind6And16AreReposted() {
        val ids = OwnReposts.repostedIds(listOf(
            ev("r1", 6, me, listOf("e", note1, "wss://x"), listOf("p", other)),
            ev("r2", 16, me, listOf("e", note2, ""), listOf("k", "30023")),
        ), me)
        assertEquals(setOf(note1, note2), ids)
    }

    /** The bug: another account's reposts must not turn your button green. */
    @Test fun anotherAccountsRepostsDoNotCount() {
        val ids = OwnReposts.repostedIds(listOf(
            ev("r1", 6, other, listOf("e", note1)),
            ev("r2", 6, me, listOf("e", note2)),
        ), me)
        assertEquals(setOf(note2), ids)
        assertTrue(OwnReposts.repostedIds(listOf(ev("r1", 6, other, listOf("e", note1))), me).isEmpty())
    }

    @Test fun deletedRepostDoesNotCount() {
        val ids = OwnReposts.repostedIds(listOf(
            ev("r1", 6, me, listOf("e", note1)),
            ev("r2", 6, me, listOf("e", note2)),
            ev("d1", 5, me, listOf("e", "r1")),
            // Someone else cannot delete your repost.
            ev("d2", 5, other, listOf("e", "r2")),
        ), me)
        assertEquals(setOf(note2), ids)
    }

    @Test fun otherKindsAndBadTagsAreIgnored() {
        val ids = OwnReposts.repostedIds(listOf(
            ev("n1", 1, me, listOf("e", note1)),
            ev("r1", 6, me, listOf("p", other)),
            ev("r2", 6, me, listOf("e", "short")),
            ev("r3", 6, me, listOf("e", note3)),
        ), me)
        assertEquals(setOf(note3), ids)
    }

    @Test fun filterAsksOnlyTheAccountsOwnEvents() {
        assertEquals("""{"kinds":[6,16,5],"authors":["$me"],"limit":500}""", OwnReposts.filter(me))
    }
}
