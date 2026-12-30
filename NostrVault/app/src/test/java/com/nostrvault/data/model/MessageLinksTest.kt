package com.nostrvault.data.model

import com.nostrvault.data.model.MessageLinks.Token
import com.nostrvault.relay.HavenBridge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The links in a chat message: what counts as one, what it is called, and where its card sits. */
class MessageLinksTest {
    private val id = "ab".repeat(32)
    private val author = "a1".repeat(32)
    private val hint = "wss://picked-by-the-sender.example"
    private val note = HavenBridge.hexToNote1(id)!!
    private val nevent = HavenBridge.encodeNevent(id, author, 1)!!
    private val article = HavenBridge.encodeNaddr("a-post", author, 30023)!!
    private val npub = HavenBridge.encodeNpub(author)!!

    private fun words(text: String) = MessageLinks.parse(text).words.joinToString("") { (it as Token.Text).text }
    private fun keys(text: String) = MessageLinks.parse(text).cards.map { it.key }

    @Test fun labelsComeFromTheKindAlone() {
        val table = mapOf(
            "Article" to listOf(30023, 30024),
            "Live stream" to listOf(30311),
            "Song" to listOf(36787, 31337),
            "Podcast" to listOf(30054),
            "List" to (30000..30007).toList() + listOf(30015, 30030, 34139, 39089, 39092),
            "Listing" to listOf(30018, 30020, 30402, 30403),
            "Group" to listOf(39000),
            "Post" to listOf(null, 1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236),
            "Nostr link" to listOf(0, 3, 4, 1059, 30008, 30078, 31990, 40000),
        )
        for ((label, kinds) in table) for (kind in kinds) assertEquals("$kind", label, MessageLinks.kindLabel(kind))
    }

    @Test fun aCodeIsACardInEveryFormItIsWritten() {
        for (code in listOf(note, nevent, article)) {
            val key = MessageLinks.ref(code)!!.key
            for (written in listOf("nostr:$code", "@nostr:$code", "NOSTR:${code.uppercase()}", "nostr:$code,", "(nostr:$code", "https://nostrvault.app/thread/$code")) {
                assertEquals(written, listOf(key), keys(written))
            }
        }
        assertEquals(listOf(id), keys("https://www.nostrvault.app/thread/$id?x=1."))
    }

    @Test fun aPlainCodeIsAShortLinkInTheWordsAndNeverACard() {
        for (code in listOf(note, nevent, article)) {
            for (written in listOf(code, "@$code", "$code.", "($code")) {
                val parsed = MessageLinks.parse("see $written")
                assertEquals(written, emptyList<Token>(), parsed.items)
                val link = com.nostrvault.ui.components.MessageMentions.pieces(parsed.words, emptyMap())
                    .filterIsInstance<com.nostrvault.ui.components.MessageMentions.Piece.Link>().single()
                assertEquals("nostr:$code", link.url)
                assertEquals(code.take(code.indexOf('1') + 3) + "…" + code.takeLast(4), link.label)
            }
        }
        // Beside its framed twin it stays a link.
        assertEquals(listOf(id), keys("$note nostr:$nevent"))
    }

    @Test fun theLinkNamesItsKindAndAuthorAndNeverARelay() {
        val ref = MessageLinks.ref(nevent)!!
        assertEquals(MessageRef(nevent, id, author, 1), ref)
        assertEquals("naddr:30023:$author:a-post", MessageLinks.ref(article)!!.key)
        assertNull(MessageLinks.ref(note)!!.author)
        // Two links that differ only by the relay the sender named ask for the same post.
        val hinted = com.nostrvault.data.model.groups.Bech32Tlv.encode("nevent", tlv(0, hex(id)) + tlv(1, hint.toByteArray()) + tlv(2, hex(author)) + tlv(3, byteArrayOf(0, 0, 0, 1)))
        assertEquals(ref.copy(code = hinted), MessageLinks.ref(hinted))
    }

    @Test fun theCodeLeavesTheWordsWithTheFullStopOrCommaAfterIt() {
        assertEquals("look at this", words("look at this nostr:$nevent."))
        assertEquals("look at this nice", words("look at this nostr:$nevent, nice"))
        assertEquals("one\ntwo", words("one\nnostr:$article\ntwo"))
        assertEquals("one\n\ntwo", words("one\n\nnostr:$article\ntwo"))
        assertEquals("after", words("nostr:$note after"))
        assertEquals("", words("  nostr:$note\nnostr:$article "))
        assertEquals("a b c", words("a nostr:$note b nostr:$article c"))
    }

    @Test fun theSameLinkTwiceIsOneCard() {
        assertEquals(listOf(id), keys("nostr:$note nostr:$note nostr:$nevent"))
        assertEquals("and", words("nostr:$note and nostr:$nevent"))
    }

    @Test fun pastTenCardsAPostStaysAsItsLabel() {
        val codes = (1..12).map { "nostr:" + HavenBridge.encodeNaddr("p$it", author, 30023)!! }
        val parsed = MessageLinks.parse(codes.joinToString(" "))
        assertEquals(10, parsed.cards.size)
        assertEquals(2, parsed.words.count { it is Token.Post })
        // One already shown as a card isn't named again.
        assertEquals(10, MessageLinks.parse((codes.take(10) + codes[0]).joinToString(" ")).cards.size)
    }

    @Test fun peopleGroupsAndPagesStayInTheWords() {
        val group = "https://nostrvault.app/g/groups.example'abc"
        val tokens = MessageLinks.tokens("$npub https://nostrvault.app/p/$npub $group https://youtu.be/dQw4w9WgXcQ.")
        assertEquals(Token.Person(npub, author, shared = false), tokens[0])
        assertEquals(Token.Person(npub, author, shared = true), tokens[2])
        assertEquals(group, (tokens[4] as Token.Group).link)
        assertEquals(Token.Web("https://youtu.be/dQw4w9WgXcQ"), tokens[6])
        assertEquals(Token.Text("."), tokens[7])
    }

    @Test fun aGroupsAddressIsAGroupNotACard() {
        val naddr = com.nostrvault.data.model.groups.GroupLink.naddr(com.nostrvault.data.model.groups.GroupRef("wss://groups.example", "abc"))
        for (written in listOf(naddr, "nostr:$naddr")) {
            assertTrue(MessageLinks.tokens(written).single() is Token.Group)
            assertEquals(emptyList<MessageRef>(), MessageLinks.parse(written).cards)
        }
    }

    @Test fun aLinkKeepsItsOwnBracketsAndDropsTheSentences() {
        assertEquals(Token.Web("https://en.wikipedia.org/wiki/A_(b)"), MessageLinks.tokens("https://en.wikipedia.org/wiki/A_(b)").single())
        assertEquals(Token.Web("https://a.example/x"), MessageLinks.tokens("(https://a.example/x).")[1])
    }

    @Test fun wordsThatOnlyLookLikeACodeStayAsWritten() {
        for (text in listOf("note1st", "npub1", "$npub@host.example", "$npub.host.example", "x$note", "plain  words\n\n here", "nostrvault://group?x=1")) {
            assertEquals(listOf(Token.Text(text)), MessageLinks.tokens(text))
        }
        // One inside a page's address stays part of it.
        assertEquals(Token.Web("https://njump.me/$nevent"), MessageLinks.tokens("https://njump.me/$nevent").single())
        assertTrue(MessageLinks.tokens("nostr:nevent1qqqq").single() is Token.Unreadable)
    }

    @Test fun aRepliesOwnCodeGoesOnlyWhenItNamesTheParent() {
        assertEquals("yes", MessageLinks.withoutReplyCode("nostr:$nevent\n\nyes", id))
        assertEquals("yes", MessageLinks.withoutReplyCode("$note yes", id.uppercase()))
        for (text in listOf("nostr:$nevent", "nostr:$nevent \n", "yes nostr:$nevent")) assertEquals(text, MessageLinks.withoutReplyCode(text, id))
        assertEquals("nostr:$nevent\nyes", MessageLinks.withoutReplyCode("nostr:$nevent\nyes", "cd".repeat(32)))
        assertEquals("nostr:$nevent\nyes", MessageLinks.withoutReplyCode("nostr:$nevent\nyes", null))
    }

    @Test fun oneLineNeverShowsACode() {
        val profiles = mapOf(author to FeedProfile(author, name = "alice"))
        fun line(text: String) = MessageLine.of(text, profiles)
        assertEquals("Post", line("nostr:$nevent"))
        assertEquals("Article", line(article))
        assertEquals("hi @alice", line("hi $npub"))
        assertEquals("@alice", line("https://nostrvault.app/p/$npub"))
        assertEquals("Post", line("https://nostrvault.app/thread/$nevent"))
        assertEquals("njump.me", line("https://njump.me/$nevent"))
        assertEquals("Nostr link", line("nostr:nevent1qqqq"))
        assertEquals("yes", line("nostr:$nevent\nyes"))
        assertEquals("see https://example.com/page", line("see\nhttps://example.com/page"))
        assertEquals("Group", line("nostrvault://group?ref=groups.example%27abc"))
        assertEquals("Photo", line("https://a.example/b.jpg"))
        assertEquals("", line("  "))
        // Someone this device doesn't know is the short stub, not the whole key.
        assertEquals("@${npub.take(10)}…", MessageLine.of(npub))
    }

    private fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private fun tlv(type: Int, value: ByteArray) = byteArrayOf(type.toByte(), value.size.toByte()) + value
}
