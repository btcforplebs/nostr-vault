package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.Bech32Tlv
import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.components.MessageMentions.Piece
import org.junit.Assert.assertEquals
import org.junit.Test

class MessageMentionsTest {
    private val alice = "a1".repeat(32)
    private val stranger = "b2".repeat(32)
    private val aliceNpub = HavenBridge.encodeNpub(alice)!!
    private val strangerNprofile = HavenBridge.encodeNprofile(stranger, listOf("wss://relay.example"))!!
    private val profiles = mapOf(alice to FeedProfile(alice, name = "alice"))

    @Test
    fun `a known person is a tappable name and the words around it stay as written`() {
        assertEquals(
            listOf(Piece.Plain("hi "), Piece.Mention("@alice", alice), Piece.Plain(" **look**")),
            MessageMentions.pieces("hi nostr:$aliceNpub **look**", profiles),
        )
    }

    @Test
    fun `a stranger is a short stub that opens nothing`() {
        val pieces = MessageMentions.pieces("ask nostr:$strangerNprofile", profiles)
        assertEquals(Piece.Mention("@${strangerNprofile.take(10)}…", null), pieces.last())
    }

    @Test
    fun `a bare npub is a mention too`() {
        assertEquals(listOf(Piece.Mention("@alice", alice)), MessageMentions.pieces(aliceNpub, profiles))
    }

    @Test
    fun `text with no mention is one plain piece`() {
        assertEquals(listOf(Piece.Plain("just words")), MessageMentions.pieces("just words", profiles))
    }

    // Note links: a "Note" (or "Group") link that opens on a tap, never a card that loads by itself.

    private val noteId = "c3".repeat(32)
    private val otherId = "d4".repeat(32)
    private val note1 = Bech32Tlv.encode("note", noteId.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
    private val nevent = HavenBridge.encodeNevent(otherId, alice, 1)!!
    private val article = HavenBridge.encodeNaddr("post", alice, 30023)!!
    private val group = HavenBridge.encodeNaddr("room", alice, 39000)!!

    @Test
    fun `note nevent and naddr read as Note links that keep their nostr link`() {
        assertEquals(
            listOf(
                Piece.Plain("see "), Piece.NoteLink("Note", "nostr:$note1", noteId),
                Piece.Plain(" and "), Piece.NoteLink("Note", "nostr:$nevent", otherId),
                Piece.Plain(" and "), Piece.NoteLink("Note", "nostr:$article", null),
            ),
            MessageMentions.pieces("see nostr:$note1 and nostr:$nevent and nostr:$article", profiles),
        )
    }

    @Test
    fun `a group naddr reads Group`() {
        assertEquals(
            listOf(Piece.Plain("join "), Piece.NoteLink("Group", "nostr:$group", null)),
            MessageMentions.pieces("join nostr:$group", profiles),
        )
    }

    @Test
    fun `mentions and note links keep their order`() {
        assertEquals(
            listOf(Piece.NoteLink("Note", "nostr:$note1", noteId), Piece.Plain(" by "), Piece.Mention("@alice", alice)),
            MessageMentions.pieces("nostr:$note1 by nostr:$aliceNpub", profiles),
        )
    }

    @Test
    fun `a note link with a bad checksum stays as written`() {
        val broken = note1.dropLast(1) + (if (note1.last() == 'q') "p" else "q")
        assertEquals(listOf(Piece.Plain("nostr:$broken")), MessageMentions.pieces("nostr:$broken", profiles))
    }

    @Test
    fun `an uppercase link is read and opened lowercased`() {
        assertEquals(
            listOf(Piece.NoteLink("Note", "nostr:$note1", noteId)),
            MessageMentions.pieces("nostr:${note1.uppercase()}", profiles),
        )
    }

    @Test
    fun `linked note ids are the hex ids of note1 and nevent, repeats dropped`() {
        val text = "nostr:$note1 nostr:$note1 nostr:$nevent nostr:$article"
        assertEquals(listOf(noteId, otherId), MessageMentions.linkedNoteIds(text))
    }
}
