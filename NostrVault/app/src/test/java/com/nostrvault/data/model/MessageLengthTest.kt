package com.nostrvault.data.model

import com.nostrvault.relay.HavenBridge
import com.nostrvault.ui.components.MessageMentions
import com.nostrvault.ui.screens.dm.DMAttachment
import com.nostrvault.ui.screens.groups.GroupChatMedia
import com.nostrvault.util.CleanMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.system.measureTimeMillis

/** A message's bubble and its one line take about as long to work out as the message is long. */
class MessageLengthTest {
    private val long = 32_000
    private val id = "cd".repeat(32)
    private val note = "nostr:" + HavenBridge.hexToNote1(id)!!
    private fun fill(text: String) = text.repeat(long / text.length + 1).take(long)

    private val messages = mapOf(
        "spaces after a card" to "$note x${" ".repeat(long)}y",
        "newlines after a card" to "$note x${"\n".repeat(long)}y",
        "a link and dots" to "https://x.example/a?" + ".".repeat(long),
        "a picture and dots" to "https://x.example/a.jpg" + ".".repeat(long),
        "dots" to ".".repeat(long),
        "a link and brackets" to "https://x.example/a" + ")".repeat(long),
        "a link and square brackets" to "https://x.example/a" + "]".repeat(long),
        "opened brackets" to "https://x.example/a" + "(".repeat(long / 2) + ")".repeat(long / 2),
        "one word" to "a".repeat(long),
        "half codes" to fill("nostr:note1qqq "),
        "half codes in one run" to fill("nostr:nevent1"),
        "bare half codes" to fill("npub1qqq@"),
        "ats" to "@".repeat(long),
        "many links" to fill("https://a.example/1 "),
        "links in one run" to fill("https://"),
        "the same card" to fill("$note "),
        "many cards" to (0 until long / 70).joinToString(" ") { "nostr:" + HavenBridge.hexToNote1("%064x".format(it + 1))!! },
        "group links" to fill("https://nostrvault.app/g/x?a=1 "),
        "our own links" to fill("https://nostrvault.app/thread/note1q "),
        "invoices" to fill("$INVOICE "),
        "half invoices" to fill("lnbc1qqq "),
        "invoices in one run" to fill("lnbc1"),
        "one long invoice" to "lnbc1" + "q".repeat(long),
        "invoice digits" to "lnbc" + "1".repeat(long),
        "lightning" to fill("lightning:"),
        "cashu tokens" to fill("cashuA" + "x".repeat(60) + " "),
        "one long cashu token" to "cashuA" + "x".repeat(long),
        "cashu in one run" to fill("cashu:"),
        "audio links" to fill("https://a.example/a.mp3 "),
        "emoji" to fill(":cat:"),
        "colons" to ":".repeat(long),
        "locked file links" to fill("(https://x.example/a#nv-dm=AAAA) "),
        "locked file links in one run" to fill("https://x.example/a#nv-dm=AAAA;"),
        "marks" to fill("#nv-dm="),
        "brackets before a locked file link" to "(".repeat(long) + "https://x.example/a#nv-dm=AAAA" + ")".repeat(long),
        "a locked file link" to "https://x.example/a#nv-dm=" + "A".repeat(long),
    )

    private fun bubble(text: String) {
        val emoji = MessageEmoji.of(text, listOf(listOf("emoji", "cat", CAT)))
        val own = MessageLinks.withoutReplyCode(text, id)
        for (parts in listOf(DMAttachment.split(own, withVideos = true), GroupChatMedia.parts(own, emptyList()))) {
            val parsed = MessageLinks.parse(parts.text)
            for (piece in MessageMentions.pieces(parsed.words, emptyMap())) {
                if (piece is MessageMentions.Piece.Plain) MessageEmoji.runs(CleanMode.mask(piece.text, setOf("word")), emoji, setOf(CAT))
            }
        }
    }

    @Test fun aLongMessageIsWorkedOutAtOnce() {
        for (text in messages.values) { bubble(text.take(500)); MessageLine.of(text.take(500)) }
        val slow = messages.flatMap { (name, text) ->
            listOf("bubble" to measureTimeMillis { bubble(text) }, "line" to measureTimeMillis { MessageLine.of(text) })
                .filter { it.second > LIMIT_MS }.map { (what, ms) -> "$name, $what: $ms ms" }
        }
        assertEquals(emptyList<String>(), slow)
    }

    @Test fun aLinkLosesOnlyWhatEndsTheSentence() {
        fun url(text: String) = (MessageLinks.tokens(text).first() as MessageLinks.Token.Web).url
        assertEquals("https://x.example/a", url("https://x.example/a)))..."))
        assertEquals("https://x.example/a_(b)", url("https://x.example/a_(b))."))
        assertEquals("https://x.example/a_(b)", url("https://x.example/a_(b),"))
        assertEquals("https://x.example/[a](b)", url("https://x.example/[a](b)])"))
        assertEquals("https://x.example/a(", url("https://x.example/a("))
    }

    @Test fun wordsWithNoLinkAreOnePiece() {
        assertEquals(listOf(MessageLinks.Token.Text("hello there")), MessageLinks.tokens("hello there"))
        assertEquals(emptyList<MessageLinks.Token>(), MessageLinks.tokens(""))
        assertTrue(MessageLinks.tokens("see $note").any { it is MessageLinks.Token.Post })
    }

    private companion object {
        const val LIMIT_MS = 500L
        const val CAT = "https://e.example/cat.png"
        const val INVOICE = "lnbc21u1p50l9cqpp5qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0sdq6gdhkven9v5sxvmmjypxx7em9dcxqrrssqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsz8ap9"
    }
}
