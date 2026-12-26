package com.nostrvault.ui.components

import com.nostrvault.data.model.FeedProfile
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

    @Test
    fun `only the first 200 links open something`() {
        val links = (1..250).map { "https://a.example/$it" }
        val pieces = MessageMentions.pieces(links.joinToString(" "), profiles)
        assertEquals(links.take(200), pieces.filterIsInstance<Piece.Link>().map { it.url })
        assertEquals("the words are all there", links.joinToString(" "), pieces.joinToString("") {
            when (it) { is Piece.Plain -> it.text; is Piece.Link -> it.label; is Piece.Mention -> it.label }
        })
        val people = MessageMentions.pieces("nostr:$aliceNpub ".repeat(250), profiles).filterIsInstance<Piece.Mention>()
        assertEquals(200, people.count { it.pubkey != null })
        assertEquals(250, people.count { it.label == "@alice" })
    }
}
