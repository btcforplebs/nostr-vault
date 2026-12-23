package com.nostrvault.service

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.DraftEvents
import com.nostrvault.data.model.DraftRelays
import com.nostrvault.data.model.DraftStore
import com.nostrvault.ui.screens.ComposeRelaysTarget
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Where a draft's chosen relays are kept: its sealed tags and the drafts file. iOS: ChosenRelaysTests. */
class DraftChosenRelaysTest {
    @get:Rule val tmp = TemporaryFolder()
    private val relays = listOf("wss://one.example", "wss://two.example")
    private val file get() = File(tmp.root, "drafts.json")

    private fun service(): DraftService {
        val context = mockk<Context>(relaxed = true)
        every { context.filesDir } returns tmp.root
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.activeAccountHexPubkey } returns MutableStateFlow("alice")
        return DraftService(context, config, mockk(relaxed = true), mockk(relaxed = true))
    }

    private fun waitForFile(text: String) {
        val end = System.currentTimeMillis() + 3_000
        while (!(file.exists() && file.readText().contains(text)) && System.currentTimeMillis() < end) Thread.sleep(10)
        assertTrue("saved: $text", file.readText().contains(text))
    }

    /** Only d and k outside, the relays inside, and the other side reads them back. */
    @Test fun theRelaysAreSealedWithTheText() = runBlocking {
        for (chosen in listOf(relays, emptyList())) {
            var inside = ""
            val draft = Draft(id = "1", content = "gm", targetRelays = chosen)
            val cipher = "A".repeat(132)
            val sealed = DraftEvents.seal(draft.content, DraftEvents.tagsToSave(draft), 1_793_000_000_000) { inside = it; cipher }!!
            assertEquals(listOf(listOf("d", "1"), listOf("k", "1")), sealed.tags)
            assertFalse(sealed.content.contains("example"))
            assertTrue(inside.contains(DraftRelays.TAG))
            val opened = DraftEvents.open(sealed.content, sealed.tags) { inside }!!
            assertEquals(chosen, DraftEvents.fromEvent(opened.content, "alice", opened.tags, 1)!!.targetRelays)
        }
    }

    @Test fun theyAreStillThereAfterARestart() {
        service().saveDraft(Draft(id = "d", content = "gm", targetRelays = relays))
        waitForFile("one.example")
        assertEquals(relays, service().findDraft("d")!!.targetRelays)
    }

    /** What the app before this one left on disk after fetching an iPhone's draft: the tag, no field. */
    @Test fun aDraftAlreadyOnThisPhoneGetsItsRelaysFromItsTags() {
        val old = Draft(id = "d", content = "gm", pubkey = "alice", tags = listOf(listOf("d", "d"), listOf(DraftRelays.TAG) + relays))
        file.writeText(Json.encodeToString(DraftStore(listOf(old))))
        assertFalse(file.readText().contains("targetRelays"))
        assertEquals(relays, service().findDraft("d")!!.targetRelays)
    }

    @Test fun aSaveWithoutRelaysKeepsTheOnesTheDraftHas() {
        val drafts = service()
        drafts.saveDraft(Draft(id = "d", content = "gm", targetRelays = relays))
        val again = drafts.saveDraft(Draft(id = "d", content = "gm, edited"))
        assertEquals("gm, edited", again.content)
        assertEquals(relays, again.targetRelays)
        assertEquals(listOf(again), drafts.allDrafts.value)
    }

    @Test fun anOrdinaryDraftIsSavedAsBefore() {
        val drafts = service()
        val plain = drafts.saveDraft(Draft(id = "d", content = "gm"))
        assertNull(plain.targetRelays)
        assertEquals(listOf(listOf("d", "d"), listOf("k", "1")), DraftEvents.tagsToSave(plain))
        waitForFile("\"gm\"")
        assertFalse(file.readText().contains("targetRelays"))
    }

    @Test fun theRulesMatchTheiPhones() {
        assertNull(DraftRelays.read(listOf(listOf("d", "1")) + DraftRelays.tags(null)))
        assertEquals(emptyList<String>(), DraftRelays.read(DraftRelays.tags(emptyList())))
        assertEquals(relays, DraftRelays.merged(newer = null, older = relays))
        assertEquals(emptyList<String>(), DraftRelays.merged(newer = emptyList(), older = relays))
        assertEquals(relays, DraftRelays.effective(draft = relays, composer = null))
        assertEquals(relays, DraftRelays.effective(draft = null, composer = relays))
        assertNull(DraftRelays.effective(draft = null, composer = null))
    }

    @Test fun aPostIsRefusedOnlyWhenNoRelayCanBeTried() {
        assertNull(ComposeRelaysTarget.refusal(relays))
        assertNull(ComposeRelaysTarget.refusal(listOf("wss://x.onion", "wss://one.example")))
        assertTrue(ComposeRelaysTarget.refusal(listOf("wss://x.onion"))!!.contains("x.onion"))
        assertTrue(ComposeRelaysTarget.refusal(emptyList())!!.startsWith("Not posted."))
    }
}
