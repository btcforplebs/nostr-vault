package com.nostrvault.data.model

import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.components.showPost
import com.nostrvault.ui.components.showingPost
import com.nostrvault.ui.screens.audio.NostrSongShare
import com.nostrvault.ui.screens.dm.DMHeldDrafts
import com.nostrvault.ui.screens.live.LiveStreamShare
import com.nostrvault.ui.screens.pastedNotes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Logen 2026-12-30: while writing, a post's code without `nostr:` gets a bar,
 * "Show the post" or "Keep as a link". Not choosing leaves the link. Twin of
 * PlainPostCodesTests.swift.
 */
class PlainPostCodesTest {
    private val id = "a".repeat(64)
    private val pubkey = "b".repeat(64)
    private val note = HavenBridge.hexToNote1("c".repeat(64))!!
    private val nevent = HavenBridge.encodeNevent(id, pubkey, 1)!!
    private val article = naddr(30023)

    private fun naddr(kind: Int) = HavenBridge.encodeNaddr("one", pubkey, kind)!!
    private fun source(file: String) = File("src/main/java/com/nostrvault/$file").readText()

    @Test fun `the bar comes for a plain post only`() {
        for (code in listOf(nevent, note, article)) {
            for (text in listOf(code, "read $code now", "@$code", "($code).", "a\n$code")) {
                assertEquals(text, listOf(code), PlainPostCodes.codes(text))
            }
            val typo = code.dropLast(1) + if (code.last() == 'q') 'p' else 'q'
            for (text in listOf("nostr:$code", "NOSTR:$code", "https://njump.me/$code", "https://nostrvault.app/thread/$code", typo)) {
                assertEquals(text, emptyList<String>(), PlainPostCodes.codes(text))
            }
        }
        for (text in listOf("", "note1st", HavenBridge.encodeNpub(pubkey)!!, HavenBridge.encodeNprofile(pubkey, emptyList())!!, naddr(39000))) {
            assertEquals(text, emptyList<String>(), PlainPostCodes.codes(text))
        }
        assertEquals("once each, in order", listOf(note, nevent), PlainPostCodes.codes("$note $nevent $note"))
    }

    /** What the bar writes is what the feed frames and the post tags; the other code stays a link. */
    @Test fun `Show the post makes it a quote`() {
        val shown = PlainPostCodes.showing(nevent, "read $nevent, then @$nevent and $note")
        assertEquals("read nostr:$nevent, then nostr:$nevent and $note", shown)
        assertEquals(listOf(note), PlainPostCodes.codes(shown))
        assertEquals(listOf(QuoteRef.EventPointer(id, pubkey)), pastedNotes(shown))
        assertEquals(listOf(id), FeedNote.fromEvent("1".repeat(64), pubkey, shown, emptyList(), 1L, 1, null).quotedEventIds)
        assertEquals(shown, PlainPostCodes.showing(nevent, shown))
    }

    @Test fun `a plain code gets no quote tag, our own shares keep theirs`() {
        val song = naddr(36787)
        val live = naddr(30311)
        val plain = "$note $nevent $article $song $live"
        assertEquals(emptyList<List<String>>(), QuoteRef.pastedQuoteTags(pastedNotes(plain), emptyList()) { pubkey })
        assertEquals(emptyList<List<String>>(), NostrSongShare.quoteTags(plain) + LiveStreamShare.quoteTags(plain))

        val songNote = NostrSongShare.noteText("Song", "Ann", song)
        assertEquals(listOf(listOf("q", "36787:$pubkey:one", ""), listOf("p", pubkey)), NostrSongShare.quoteTags(songNote))
        val liveNote = LiveStreamShare.noteText("Ann", live)
        assertEquals(listOf(listOf("q", "30311:$pubkey:one", "")), LiveStreamShare.quoteTags(liveNote))
        for (text in listOf(songNote, liveNote)) {
            assertEquals("no bar over our own share", emptyList<String>(), PlainPostCodes.codes(text))
            assertEquals("framed", 1, FeedNote.fromEvent("1".repeat(64), pubkey, text, emptyList(), 1L, 1, null).quotedEventIds.size)
        }
    }

    @Test fun `the cursor keeps its place`() {
        for (text in listOf("🧡 a $nevent mid $nevent end", "@$nevent x $nevent", nevent, "$nevent\n")) {
            val shown = PlainPostCodes.showing(nevent, text)
            val inside = PlainPostCodes.ranges(nevent, text)
            for (at in 0..text.length) {
                if (inside.any { at > it.first && at <= it.last }) continue
                val post = TextFieldValue(text, TextRange(at)).showingPost(nevent)
                val box = TextFieldState(text, TextRange(at)).apply { showPost(nevent) }
                assertEquals(shown, post.text)
                assertEquals(shown, box.text.toString())
                assertEquals(post.selection, box.selection)
                assertTrue(post.selection.collapsed)
                assertEquals("$at in $text", PlainPostCodes.showing(nevent, text.take(at)), shown.take(post.selection.start))
            }
        }
        val all = TextFieldValue("a $nevent b", TextRange(0, nevent.length + 4)).showingPost(nevent)
        assertEquals("a selection stays one", TextRange(0, nevent.length + 10), all.selection)
    }

    /** Post and Send never look at the bar, so no choice sends the words as written. */
    @Test fun `Post and Send work without choosing`() {
        for (file in listOf("ui/screens/compose/ComposeNoteViewModel.kt", "ui/screens/groups/GroupChatScreen.kt")) {
            assertFalse(file, source(file).let { "PlainRef" in it || "PlainPostCodes" in it })
        }
        val canPost = source("ui/screens/compose/ComposeNoteScreen.kt").substringAfter("onClick = { viewModel.publish(onPublished) },").substringBefore("colors =")
        assertTrue(canPost, "enabled = (content.isNotBlank() || attachments.isNotEmpty()) && !isPublishing && !fetchingGif" in canPost)
        val dm = source("ui/screens/dm/DMThreadScreen.kt")
        assertTrue("val canSend = (field.text.isNotBlank() || attachments.isNotEmpty()) && !isSending\n" in dm)
        assertFalse("lain" in dm.substringAfter("fun sendMessage()").substringBefore("private suspend fun sendLegacy"))
    }

    @Test fun `posts, replies, messages and groups have it`() {
        for (file in listOf("ui/screens/compose/ComposeNoteScreen.kt", "ui/screens/dm/DMThreadScreen.kt", "ui/screens/groups/GroupComposer.kt")) {
            assertTrue(file, " PlainRefBar(" in source(file))
        }
    }

    @Test fun `a draft with a plain code comes back unchanged`() {
        val text = "read $nevent and $article"
        val json = kotlinx.serialization.json.Json
        val draft = Draft(id = "d", content = text, pubkey = pubkey)
        assertEquals(text, json.decodeFromString(Draft.serializer(), json.encodeToString(Draft.serializer(), draft)).content)
        DMHeldDrafts.keep("me", pubkey, DMHeldDrafts.Held(text))
        assertEquals(text, DMHeldDrafts.take("me", pubkey)?.text)
    }
}
