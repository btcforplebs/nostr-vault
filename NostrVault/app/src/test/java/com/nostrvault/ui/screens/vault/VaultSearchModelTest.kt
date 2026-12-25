package com.nostrvault.ui.screens.vault

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.VaultSearchLogic
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Test

/** [VaultSearchModel.sectionsFor]: what the Vault's search shows for your notes and the ones you engaged with. */
class VaultSearchModelTest {
    // Made-up keys.
    private val alice = "a1".repeat(32)
    private val bob = "b2".repeat(32)
    private val mallory = "d4".repeat(32)

    private fun note(
        id: String,
        pubkey: String = alice,
        content: String = "hello",
        createdAt: Long = 1_000,
        kind: Int = 1,
        tags: List<List<String>> = emptyList(),
    ) = FeedNote.fromEvent(id, pubkey, content, tags, createdAt, kind)

    private fun sections(
        query: String,
        found: List<FeedNote> = emptyList(),
        blocked: Set<String> = emptySet(),
        authorOf: (String) -> String? = { null },
        authors: Set<String> = setOf(alice),
    ) = VaultSearchModel.sectionsFor(query, found, blocked, authorOf, authors)

    @Test
    fun blockedPeoplesNotesAreRemovedButYoursStay() {
        val parent = "e".repeat(64)
        val r = sections(
            "hello",
            found = listOf(
                note("1".repeat(64), pubkey = alice),
                note("2".repeat(64), pubkey = mallory),
                note("3".repeat(64), pubkey = bob, tags = listOf(listOf("e", parent, "", "reply"))),
                note("4".repeat(64), pubkey = bob),
                // Your own reply to a blocked person's note is still yours.
                note("5".repeat(64), pubkey = alice, tags = listOf(listOf("e", parent, "", "reply"))),
            ),
            blocked = setOf(mallory),
            authorOf = { if (it == parent) mallory else null },
        )
        assertEquals(setOf("1".repeat(64), "4".repeat(64), "5".repeat(64)), r.notes.map { it.id }.toSet())
    }

    @Test
    fun aNoteYouWroteAndLikedShowsOnce() {
        val mine = note("1".repeat(64))
        val r = sections("hello", found = listOf(mine, mine))
        assertEquals(listOf("1".repeat(64)), r.notes.map { it.id })
    }

    @Test
    fun notesComeOutNewestFirst() {
        val r = sections(
            "hello",
            found = listOf(note("1".repeat(64), createdAt = 100), note("2".repeat(64), createdAt = 300), note("3".repeat(64), createdAt = 200)),
        )
        assertEquals(listOf("2".repeat(64), "3".repeat(64), "1".repeat(64)), r.notes.map { it.id })
    }

    @Test
    fun kindsOutsideNoteKindsAreDropped() {
        assertTrue(6 !in VaultSearchLogic.NOTE_KINDS && 7 !in VaultSearchLogic.NOTE_KINDS)
        val r = sections(
            "hello",
            found = listOf(
                note("1".repeat(64), kind = 1),
                note("6".repeat(64), kind = 6),
                note("7".repeat(64), kind = 7),
                note("a".repeat(64), kind = 30023),
                note("b".repeat(64), kind = 20),
            ),
        )
        assertEquals(setOf("1".repeat(64), "a".repeat(64), "b".repeat(64)), r.notes.map { it.id }.toSet())
    }

    @Test
    fun hashtagsAndLinksComeFromTheKeptNotesOnly() {
        val kept = note("1".repeat(64), pubkey = bob, content = "hello #nostrkept https://kept.example/a", createdAt = 100)
        val blockedNote = note("2".repeat(64), pubkey = mallory, content = "hello #nostrblocked https://blocked.example/b", createdAt = 200)
        val reaction = note("3".repeat(64), pubkey = bob, content = "hello #nostrreaction https://reaction.example/c", createdAt = 300, kind = 7)
        val r = sections("hello nostr", found = listOf(kept, blockedNote, reaction), blocked = setOf(mallory))
        assertEquals(listOf("nostrkept"), r.hashtags)
        assertEquals(listOf("https://kept.example/a"), r.links.map { it.url })
        assertEquals(listOf("1".repeat(64)), r.links.map { it.noteId })
    }

    /** A walk that did not reach its end never reads as everything (Tron, PR 740). */
    @Test
    fun aWalkThatDidNotFinishIsCutShort() {
        assertEquals(VaultSearchLogic.Status.SEARCHING, VaultSearchModel.statusOf(isRunning = true, incomplete = true))
        assertEquals(VaultSearchLogic.Status.DONE, VaultSearchModel.statusOf(isRunning = false, incomplete = false))
        assertEquals(VaultSearchLogic.Status.CUT_SHORT, VaultSearchModel.statusOf(isRunning = false, incomplete = true))
        // A dropped socket or a CLOSED is as incomplete as a timeout; a clean end is not.
        assertTrue(com.nostrvault.service.GlobalSearchSession.isIncomplete(timedOut = true, error = null, closedReason = null))
        assertTrue(com.nostrvault.service.GlobalSearchSession.isIncomplete(timedOut = false, error = "connection closed", closedReason = null))
        assertTrue(com.nostrvault.service.GlobalSearchSession.isIncomplete(timedOut = false, error = null, closedReason = "auth-required: x"))
        assertFalse(com.nostrvault.service.GlobalSearchSession.isIncomplete(timedOut = false, error = null, closedReason = null))
    }


    // ── Likes, reposts ──

    private fun event(json: String): JsonObject = Json.parseToJsonElement(json).jsonObject

    @Test
    fun yourReactionsAndRepostsPointAtTheirLastETag() {
        val root = "1".repeat(64)
        val liked = "2".repeat(64)
        val reposted = "3".repeat(64)
        val disliked = "4".repeat(64)
        val events = listOf(
            event("""{"kind":7,"pubkey":"$alice","content":"+","tags":[["e","$root"],["e","$liked"],["p","$bob"]]}"""),
            event("""{"kind":6,"pubkey":"$alice","content":"","tags":[["e","$reposted",""],["p","$bob"]]}"""),
            event("""{"kind":7,"pubkey":"$alice","content":"-","tags":[["e","$disliked"]]}"""),
            // Someone else's like, a reaction with no e tag, and a bad id are not yours to search.
            event("""{"kind":7,"pubkey":"$bob","content":"+","tags":[["e","${"5".repeat(64)}"]]}"""),
            event("""{"kind":7,"pubkey":"$alice","content":"+","tags":[["a","30023:$bob:x"]]}"""),
            event("""{"kind":16,"pubkey":"$alice","content":"","tags":[["e","not-hex"]]}"""),
        )
        assertEquals(setOf(liked, reposted), VaultOwnEngaged.targetsOf(events, alice))
    }

    @Test
    fun theOwnEngagementFilterAsksForYourLikesAndReposts() {
        val filter = Json.parseToJsonElement(VaultOwnEngaged.ownEngagementFilter(alice)).jsonObject
        assertEquals("[6,7,16]", filter["kinds"].toString())
        assertEquals("[\"$alice\"]", filter["authors"].toString())
    }

    /** The store's rule (`LocalRelaySearchPlan`): up to 1,000 as asked; asked for more, only 250. */
    private fun storePage(events: List<JsonObject>, filter: String): List<JsonObject> {
        val f = Json.parseToJsonElement(filter).jsonObject
        val limit = f["limit"].toString().toInt()
        val until = f["until"]?.toString()?.toLong() ?: Long.MAX_VALUE
        return events.filter { it["created_at"].toString().toLong() <= until }
            .sortedByDescending { it["created_at"].toString().toLong() }.take(if (limit > 1_000) 250 else limit)
    }

    @Test
    fun everyLikeIsReadPageByPage() = kotlinx.coroutines.runBlocking {
        val likes = (1..2_500).map { i ->
            event("""{"id":"like$i","kind":7,"pubkey":"$alice","content":"+","created_at":$i,"tags":[["e","${"%064x".format(i)}"]]}""")
        }
        val read = VaultOwnEngaged.ownEngagement(alice) { storePage(likes, it) }
        assertEquals(2_500, VaultOwnEngaged.targetsOf(read, alice).size)
    }

    @Test
    fun withSeveralAccountsEachResultSaysWhichItIsFrom() {
        val own = note("1".repeat(64), pubkey = bob)
        val liked = note("2".repeat(64), pubkey = mallory)
        val found = listOf(own, liked)
        val engagedBy = mapOf(liked.id to setOf(bob, alice), own.id to setOf(alice))
        val both = VaultSearchModel.sectionsFor("hello", found, emptySet(), authors = linkedSetOf(alice, bob), engagedBy = engagedBy)
        assertEquals(listOf(alice, bob), both.accounts[liked.id])
        assertEquals(listOf(alice, bob), both.accounts[own.id])
        val one = VaultSearchModel.sectionsFor("hello", found, emptySet(), authors = setOf(alice), engagedBy = engagedBy)
        assertTrue("one account: nothing to tell apart", one.accounts.isEmpty())
    }
}
